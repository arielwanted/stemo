"""Crea variantes fp16 / int8 de htdemucs.onnx y las compara con fp32 en música real.

Uso:  .venv/bin/python quantize_htdemucs.py CANCION.mp3 [--start 60] [--model htdemucs_6s]

Requiere haber ejecutado antes export_htdemucs.py.
Mide cada variante en un subproceso solo con onnxruntime (memoria realista).
Escribe las voces separadas de cada variante en weights/test/ para escucharlas.
"""

import argparse
import json
import os
import subprocess
import sys

import numpy as np
import onnx
from onnx import TensorProto, helper, numpy_helper
import soundfile as sf
import torch
from demucs.pretrained import get_model
from onnxruntime.quantization import QuantType, quantize_dynamic
from onnxruntime.transformers.float16 import convert_float_to_float16

from export_htdemucs import post, pre

HERE = os.path.dirname(os.path.abspath(__file__))
W = os.path.join(HERE, "..", "weights")

# Se ejecuta en un proceso aparte: solo numpy + onnxruntime.
RUNNER = r"""
import json, resource, sys, time
import numpy as np, onnxruntime as ort
path, inp, outp = sys.argv[1:4]
d = np.load(inp)
so = ort.SessionOptions(); so.intra_op_num_threads = 4
s = ort.InferenceSession(path, so, providers=["CPUExecutionProvider"])
feed = {"mix": d["mix"], "mag": d["mag"]}
s.run(None, feed)
t = time.time(); spec, wave = s.run(None, feed); dt = time.time() - t
np.savez(outp, spec=spec.astype(np.float32), wave=wave.astype(np.float32))
print(json.dumps({"t": dt, "rss": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024}))
"""


# Operaciones que en fp16 se desbordan (x² de la std, normalizaciones, softmax).
FP32_OPS = ["ReduceMean", "ReduceSum", "Pow", "Sqrt", "Div", "Sub",
            "InstanceNormalization", "LayerNormalization", "Softmax", "Erf"]


def fp16_weights(src, dst, min_size=1024):
    """Pesos guardados en fp16 + Cast a fp32 al cargar: la mitad de descarga,
    cálculo idéntico en fp32 (ORT pliega los Cast al crear la sesión)."""
    m = onnx.load(src)
    g, casts = m.graph, []
    for init in g.initializer:
        if init.data_type == TensorProto.FLOAT and np.prod(init.dims) >= min_size:
            name = init.name
            init.CopyFrom(numpy_helper.from_array(numpy_helper.to_array(init).astype(np.float16), name + "__fp16"))
            casts.append(helper.make_node("Cast", [name + "__fp16"], [name], to=TensorProto.FLOAT))
    nodes = casts + list(g.node)
    del g.node[:]
    g.node.extend(nodes)
    onnx.save(m, dst)


def make_variants(src, model):
    """Regenera siempre las variantes a partir del fp32 actual."""
    out = {"fp32": src}
    p = os.path.join(W, f"{model}_fp16w.onnx")
    fp16_weights(src, p)
    out["fp16w"] = p
    p = os.path.join(W, f"{model}_fp16_mixed.onnx")
    onnx.save(convert_float_to_float16(onnx.load(src), keep_io_types=True, op_block_list=FP32_OPS), p)
    out["fp16_mixed"] = p
    p = os.path.join(W, f"{model}_int8_matmul.onnx")
    quantize_dynamic(src, p, op_types_to_quantize=["MatMul", "Gemm"], weight_type=QuantType.QInt8)
    out["int8_matmul"] = p
    # Descartado: int8 también en Conv (SNR 6–16 dB vs fp32, se oye roto).
    return out


def snr(ref, est):
    return 10 * np.log10((ref ** 2).sum() / max(((ref - est) ** 2).sum(), 1e-20))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("song")
    ap.add_argument("--start", type=float, default=60.0)
    ap.add_argument("--model", default="htdemucs", help="htdemucs o htdemucs_6s")
    args = ap.parse_args()

    bag = get_model(args.model)
    m = (bag.models[0] if hasattr(bag, "models") else bag).cpu().eval()
    sr, L = m.samplerate, int(m.segment * m.samplerate)

    audio, fsr = sf.read(args.song, dtype="float32", always_2d=True)
    if fsr != sr:  # la app también tendrá que remuestrear a 44.1 kHz
        import torchaudio.functional as AF
        audio = AF.resample(torch.from_numpy(audio.T.copy()), fsr, sr).T.numpy()
    s0 = int(args.start * sr)
    seg = audio[s0:s0 + L].T
    if seg.shape[0] == 1:
        seg = np.repeat(seg, 2, 0)
    mix = torch.from_numpy(np.ascontiguousarray(seg))[None]
    with torch.no_grad():
        mag = pre(m, mix)
        ref = m(mix)[0].numpy()  # [4 fuentes, 2, L] modelo original PyTorch

    test = os.path.join(W, "test")
    os.makedirs(test, exist_ok=True)
    inp = os.path.join(test, "inputs.npz")
    np.savez(inp, mix=mix.numpy(), mag=mag.numpy())
    sf.write(os.path.join(test, "mezcla.wav"), seg.T, sr)
    vi = m.sources.index("vocals")

    print(f"segmento {args.start:.0f}s–{args.start + L / sr:.1f}s de {os.path.basename(args.song)}")
    print(f"{'variante':<13}{'MB':>7}{'s/seg':>7}{'RAM MB':>8}  SNR vs fp32 por fuente (dB)")
    for name, path in make_variants(os.path.join(W, f"{args.model}.onnx"), args.model).items():
        outp = os.path.join(test, f"out_{name}.npz")
        r = subprocess.run([sys.executable, "-c", RUNNER, path, inp, outp],
                           capture_output=True, text=True)
        if r.returncode != 0:
            print(f"{name:<13} FALLA: {r.stderr.strip().splitlines()[-1]}")
            continue
        st = json.loads(r.stdout.strip().splitlines()[-1])
        o = np.load(outp)
        with torch.no_grad():
            est = post(m, torch.from_numpy(o["spec"]), torch.from_numpy(o["wave"]))[0].numpy()
        snrs = "  ".join(f"{src}={snr(ref[i], est[i]):5.1f}" for i, src in enumerate(m.sources))
        print(f"{name:<13}{os.path.getsize(path) / 1e6:7.1f}{st['t']:7.2f}{st['rss']:8.0f}  {snrs}")
        sf.write(os.path.join(test, f"voz_{args.model}_{name}.wav"), est[vi].T, sr)
        os.remove(outp)
    print(f"voces para escuchar: {os.path.abspath(test)}")


if __name__ == "__main__":
    main()
