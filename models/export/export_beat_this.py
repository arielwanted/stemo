"""Exporta Beat This! (CPJKU, MIT) a ONNX y lo verifica contra PyTorch.

Uso (desde models/export):
  .venv/bin/python -I export_beat_this.py [small0|final0 ...]

Necesita el repositorio clonado en third_party/beat_this (fijado por commit) y los pesos en
models/weights/beat_this/<nombre>.ckpt. El ONNX contiene solo la red: espectrograma log-mel
(1, T, 128) → logits de pulso y de tiempo fuerte (1, T). El log-mel, el troceado en
fragmentos de 1500 cuadros (30 s a 50 cuadros/s) y la elección de picos van en el motor (C++).
T es dinámico: una canción de menos de 30 s va en un solo fragmento más corto, como en el original.
"""

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "third_party" / "beat_this"))
sys.path.insert(0, str(HERE))  # con python -I el directorio del script no está en sys.path

import types  # noqa: E402

# inference.py importa soxr solo para remuestrear archivos; aquí no se usa.
sys.modules.setdefault("soxr", types.ModuleType("soxr"))

import numpy as np  # noqa: E402
import onnxruntime as ort  # noqa: E402
import torch  # noqa: E402

from beat_this.inference import load_model  # noqa: E402

WEIGHTS = HERE.parent / "weights" / "beat_this"
CHUNK = 1500
MELS = 128


class Core(torch.nn.Module):
    def __init__(self, model):
        super().__init__()
        self.model = model

    def forward(self, spect):
        out = self.model(spect)
        return out["beat"], out["downbeat"]


def export(name: str) -> None:
    ckpt = WEIGHTS / f"{name}.ckpt"
    out = WEIGHTS / f"beat_this_{name}.onnx"
    model = load_model(str(ckpt), "cpu")
    core = Core(model).eval()
    params = sum(p.numel() for p in model.parameters())
    print(f"{name}: {params / 1e6:.2f} M parámetros")

    torch.manual_seed(0)
    x = torch.randn(1, CHUNK, MELS).abs() * 3  # rango parecido a log1p(1000·mel)
    with torch.inference_mode():
        torch.onnx.export(
            core,
            (x,),
            str(out),
            input_names=["spect"],
            output_names=["beat", "downbeat"],
            opset_version=17,
            dynamo=False,
            dynamic_axes={"spect": {1: "t"}, "beat": {1: "t"}, "downbeat": {1: "t"}},
        )
    print(f"  {out.name}: {out.stat().st_size / 1e6:.1f} MB")

    so = ort.SessionOptions()
    so.intra_op_num_threads = 4
    sess = ort.InferenceSession(str(out), so, providers=["CPUExecutionProvider"])
    worst = 0.0
    for seed, t in enumerate((CHUNK, 403, 1100)):
        torch.manual_seed(seed + 1)
        x = torch.randn(1, t, MELS).abs() * 3
        with torch.inference_mode():
            rb, rd = core(x)
        ob, od = sess.run(None, {"spect": x.numpy()})
        for r, o in ((rb, ob), (rd, od)):
            r = r.numpy()
            snr = 10 * np.log10(np.sum(r**2) / max(np.sum((r - o) ** 2), 1e-30))
            worst = max(worst, float(np.max(np.abs(r - o))))
            print(f"  T={t}: SNR {snr:.1f} dB, máx |Δ| {np.max(np.abs(r - o)):.2e}")
    print("  OK" if worst < 1e-2 else "  FALLO: demasiada diferencia")

    # Variante a distribuir: pesos en fp16 y Cast a fp32 al cargar (la mitad de descarga).
    from quantize_htdemucs import fp16_weights

    half = WEIGHTS / f"beat_this_{name}_fp16w.onnx"
    fp16_weights(str(out), str(half))
    print(f"  {half.name}: {half.stat().st_size / 1e6:.1f} MB")


if __name__ == "__main__":
    for n in sys.argv[1:] or ["small0", "final0"]:
        export(n)
