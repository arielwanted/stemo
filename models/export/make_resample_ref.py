"""Referencia del remuestreo a 44,1 kHz (torchaudio.functional.resample, ajustes por defecto).

Escribe en ../weights/test/resample_ref/ (float32 crudo, mono):
  <sr>.in.f32   5 s de música a <sr> Hz
  <sr>.out.f32  torchaudio.resample(in, sr, 44100)

Uso:  .venv/bin/python -I make_resample_ref.py CANCION.mp3
"""

import os
import sys

import soundfile as sf
import torch
import torchaudio.functional as AF

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "weights", "test", "resample_ref")
RATES = (48000, 32000, 22050, 96000, 8000)


def main():
    audio, fsr = sf.read(sys.argv[1], dtype="float32", always_2d=True)
    x = torch.from_numpy(audio[:, 0].copy())[int(30 * fsr):int(35 * fsr)]
    os.makedirs(OUT, exist_ok=True)
    for sr in RATES:
        xin = x if sr == fsr else AF.resample(x, fsr, sr)
        y = AF.resample(xin, sr, 44100)
        xin.numpy().astype("<f4").tofile(os.path.join(OUT, f"{sr}.in.f32"))
        y.numpy().astype("<f4").tofile(os.path.join(OUT, f"{sr}.out.f32"))
        print(f"{sr:6d} Hz: {xin.numel()} -> {y.numel()} muestras")
    print(f"OK -> {os.path.abspath(OUT)}")


if __name__ == "__main__":
    main()
