"""Referencia para separar una canción entera en el motor C++ (troceo + solape + fundido).

Reproduce demucs.api.Separator.separate_tensor: normaliza con la media / desviación del canal
mono, apply_model(split=True, overlap) y deshace la normalización. Sin desplazamientos aleatorios:
con --shifts N usa los mismos fijos que el motor (d = s·0,5 s / N, s = 0..N-1) y promedia.

Escribe en ../weights/test/song_ref/ (float32 crudo, little-endian):
  mix.f32  [2, L]      fragmento a 44,1 kHz
  ref.f32  [4, 2, L]   fuentes de PyTorch (drums, bass, other, vocals)
  cascade.f32 [3, 2, L] con --cascade: guitar, piano y other - guitar - piano, separando con
                       htdemucs_6s la pista other (redondeada a PCM16, como el other.wav del motor)

Uso:  .venv/bin/python -I make_song_ref.py CANCION.mp3 [--start 30] [--dur 30.3]
      [--shifts 1] [--overlap 0.25] [--out DIR] [--cascade]
"""

import argparse
import os

import numpy as np
import soundfile as sf
import torch
import torchaudio.functional as AF
from demucs.apply import apply_model
from demucs.pretrained import get_model

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "weights", "test", "song_ref")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("song")
    ap.add_argument("--start", type=float, default=30.0)
    ap.add_argument("--dur", type=float, default=30.3)  # no múltiplo del paso: último trozo corto
    ap.add_argument("--shifts", type=int, default=1)
    ap.add_argument("--overlap", type=float, default=0.25)
    ap.add_argument("--out", default=OUT)
    ap.add_argument("--cascade", action="store_true", help="también la cascada de 6 pistas")
    args = ap.parse_args()

    model = get_model("htdemucs").cpu().eval()
    sr = model.samplerate
    audio, fsr = sf.read(args.song, dtype="float32", always_2d=True)
    wav = torch.from_numpy(audio.T.copy())
    if wav.shape[0] == 1:
        wav = wav.repeat(2, 1)
    if fsr != sr:
        wav = AF.resample(wav, fsr, sr)
    s0 = int(args.start * sr)
    wav = wav[:2, s0:s0 + int(args.dur * sr)].contiguous()

    ref = wav.mean(0)
    mean, std = ref.mean(), ref.std() + 1e-8
    norm = ((wav - mean) / std)[None]
    max_shift = int(0.5 * sr)
    out = 0
    with torch.no_grad():
        for s in range(args.shifts):  # como apply_model(shifts), con d fijo en vez de aleatorio
            d = s * max_shift // args.shifts
            x = torch.nn.functional.pad(norm, (d, 0))
            res = apply_model(model, x, shifts=0, split=True, overlap=args.overlap)
            out = out + res[..., d:]
    out = out[0] / args.shifts * std + mean

    os.makedirs(args.out, exist_ok=True)
    wav.numpy().astype("<f4").tofile(os.path.join(args.out, "mix.f32"))
    out.numpy().astype("<f4").tofile(os.path.join(args.out, "ref.f32"))
    if args.cascade:
        # Igual que os_refine_other: other.wav (PCM16) -> normalizar con su media/desviación
        # -> htdemucs_6s -> guitar, piano y el resto.
        other = (out[2].clamp(-1, 1) * 32767).round() / 32767
        m6 = get_model("htdemucs_6s").cpu().eval()
        r = other.mean(0)
        m, sd = r.mean(), r.std() + 1e-8
        with torch.no_grad():
            y = apply_model(m6, ((other - m) / sd)[None], shifts=0, split=True, overlap=0.25)[0]
        y = y * sd + m
        g, p = y[m6.sources.index("guitar")], y[m6.sources.index("piano")]
        torch.stack([g, p, other - g - p]).numpy().astype("<f4").tofile(
            os.path.join(args.out, "cascade.f32"))
        print("cascada: guitar, piano, resto -> cascade.f32")
    print(f"L={wav.shape[1]} muestras ({wav.shape[1] / sr:.1f} s), fuentes={model.sources}")
    print(f"shifts={args.shifts} overlap={args.overlap} OK -> {os.path.abspath(args.out)}")


if __name__ == "__main__":
    main()
