"""Datos de referencia para comprobar los pulsos del motor C++ (Beat This!).

Uso (desde models/export):
  .venv/bin/python -I make_beats_ref.py [CANCION.wav [SALIDA]]
  (por defecto ../weights/test/mezcla.wav, 7,8 s; ctest usa jerico.wav → beats_ref y mezcla.wav → beats_ref_short)

Escribe en SALIDA (por defecto ../weights/test/beats_ref/) (float32 crudo, little-endian):
  sig.f32            [N]        canción en mono a 22 050 Hz (remuestreo de torchaudio = el del motor)
  spect.f32          [T][128]   log-mel de Beat This! (LogMelSpect): lo que debe dar el motor
  beat_<m>.f32       [T]        logits de pulso de la canción entera (troceo + unión originales)
  down_<m>.f32       [T]        logits de tiempo fuerte
  beats_<m>.txt                 pulsos tras el posproceso «minimal», en segundos, uno por línea
  downs_<m>.txt                 tiempos fuertes
con m = small0, final0.
"""

import sys
import types
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "third_party" / "beat_this"))
sys.modules.setdefault("soxr", types.ModuleType("soxr"))  # no se usa: remuestrea torchaudio

import numpy as np  # noqa: E402
import soundfile as sf  # noqa: E402
import torch  # noqa: E402
import torchaudio.functional as AF  # noqa: E402

from beat_this.inference import load_model, split_predict_aggregate  # noqa: E402
from beat_this.model.postprocessor import Postprocessor  # noqa: E402
from beat_this.preprocessing import LogMelSpect  # noqa: E402

WEIGHTS = HERE.parent / "weights"


def main() -> None:
    song = Path(sys.argv[1]) if len(sys.argv) > 1 else WEIGHTS / "test" / "mezcla.wav"
    OUT = Path(sys.argv[2]) if len(sys.argv) > 2 else WEIGHTS / "test" / "beats_ref"
    OUT.mkdir(parents=True, exist_ok=True)
    x, sr = sf.read(str(song), dtype="float32", always_2d=True)
    mono = torch.from_numpy(x.mean(axis=1))
    sig = AF.resample(mono, sr, 22050) if sr != 22050 else mono
    sig.numpy().astype("<f4").tofile(OUT / "sig.f32")
    print(f"{song.name}: {len(mono) / sr:.1f} s a {sr} Hz → {len(sig)} muestras a 22 050 Hz")

    with torch.inference_mode():
        spect = LogMelSpect()(sig)
    spect.numpy().astype("<f4").tofile(OUT / "spect.f32")
    print(f"spect {tuple(spect.shape)}")

    post = Postprocessor(type="minimal", fps=50)
    for m in ("small0", "final0"):
        model = load_model(str(WEIGHTS / "beat_this" / f"{m}.ckpt"), "cpu")
        with torch.inference_mode():
            p = split_predict_aggregate(spect, 1500, 6, "keep_first", model)
        beat, down = p["beat"].float(), p["downbeat"].float()
        beat.numpy().astype("<f4").tofile(OUT / f"beat_{m}.f32")
        down.numpy().astype("<f4").tofile(OUT / f"down_{m}.f32")
        bt, dt = post(beat, down)
        np.savetxt(OUT / f"beats_{m}.txt", bt, fmt="%.4f")
        np.savetxt(OUT / f"downs_{m}.txt", dt, fmt="%.4f")
        bpm = 60 / np.median(np.diff(bt)) if len(bt) > 1 else 0
        print(f"{m}: {len(bt)} pulsos, {len(dt)} tiempos fuertes, ≈ {bpm:.1f} BPM")
    print(f"OK -> {OUT}")


if __name__ == "__main__":
    main()
