"""Genera datos de referencia para comprobar la STFT / iSTFT del motor C++.

Escribe en ../weights/test/stft_ref/ (float32 crudo, little-endian):
  mix.f32   [2, L]                 mezcla real (de inputs.npz)
  mag.f32   [4, 2048, T]           pre(mix): lo que debe dar la STFT del motor
  spec.f32  [4, 4, 2048, T]        espectros de prueba (realistas: derivados de mag)
  wave.f32  [4, 2, L]              rama temporal de prueba
  out.f32   [4, 2, L]              post(spec, wave): lo que debe dar la iSTFT del motor
  ref.f32   [4, 2, L]              modelo PyTorch original completo sobre mix: lo que debe dar
                                   el motor entero (STFT -> ONNX -> iSTFT)

Uso:  .venv/bin/python -I make_stft_ref.py
"""

import os
import sys

import numpy as np
import torch
from demucs.pretrained import get_model

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # con python -I el directorio del script no está en sys.path
from export_htdemucs import post, pre  # noqa: E402

TEST = os.path.join(HERE, "..", "weights", "test")
OUT = os.path.join(TEST, "stft_ref")


def main():
    os.makedirs(OUT, exist_ok=True)
    bag = get_model("htdemucs")
    m = (bag.models[0] if hasattr(bag, "models") else bag).cpu().eval()

    mix = torch.from_numpy(np.load(os.path.join(TEST, "inputs.npz"))["mix"])
    rng = np.random.default_rng(1)
    with torch.no_grad():
        mag = pre(m, mix)
        # Cada fuente = la mezcla con otra ganancia + ruido: espectro realista, no trivial.
        gains = torch.tensor([0.7, 0.4, 0.9, 0.2]).view(1, 4, 1, 1, 1)
        spec = mag[:, None] * gains
        spec = spec + torch.from_numpy(rng.standard_normal(spec.shape).astype(np.float32)) * 0.01
        wave = torch.from_numpy(rng.standard_normal((1, 4, 2, mix.shape[-1])).astype(np.float32)) * 0.05
        out = post(m, spec, wave)
        ref = m(mix)

    for name, t in (("mix", mix), ("mag", mag), ("spec", spec), ("wave", wave), ("out", out), ("ref", ref)):
        a = t.numpy().astype("<f4")[0]
        a.tofile(os.path.join(OUT, f"{name}.f32"))
        print(f"{name:5s} {a.shape}")
    print(f"OK -> {os.path.abspath(OUT)}")


if __name__ == "__main__":
    main()
