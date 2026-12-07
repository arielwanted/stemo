"""Referencia de la carga de audio del motor (os_audio_load): decodificar + canales + 44,1 kHz.

Crea varios archivos de prueba a partir de una canción y, para cada uno, lo que debería dar el
motor: ffmpeg decodifica (a su frecuencia y canales), los canales se convierten como demucs
(mono -> se repite; >2 -> los 2 primeros) y torchaudio remuestrea a 44100 Hz.

Escribe en ../weights/test/audio_ref/:
  <nombre>.<ext>    archivo de entrada
  <nombre>.ref.f32  float32 planar [2][N] a 44100 Hz
  lista.txt         "<archivo> <umbral_dB> <con_perdida 0|1>" por línea (lo lee test_audio)

Uso:  .venv/bin/python -I make_audio_ref.py CANCION.mp3 [--start 30] [--dur 40]
"""

import argparse
import os
import shutil
import subprocess

import numpy as np
import torch
import torchaudio.functional as AF

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "weights", "test", "audio_ref")

# nombre, extensión, argumentos de ffmpeg para crearlo, umbral SNR (dB), con pérdida
CASES = [
    ("orig_mp3", "mp3", None, 25, 1),  # la canción original, tal cual (48 kHz estéreo)
    ("aac_mono_44k", "m4a", ["-ac", "1", "-ar", "44100", "-c:a", "aac", "-b:a", "128k"], 25, 1),
    ("aac_48k", "m4a", ["-ar", "48000", "-c:a", "aac", "-b:a", "192k"], 25, 1),
    # Android entrega el FLAC en 16 bits: techo ~77 dB (cuantizado), no 140.
    ("flac_96k_s24", "flac", ["-ar", "96000", "-sample_fmt", "s32", "-bits_per_raw_sample", "24"], 70, 0),
    ("wav_22k_s16", "wav", ["-ar", "22050", "-c:a", "pcm_s16le"], 90, 0),
    ("wav_6ch_48k", "wav", ["-ac", "6", "-ar", "48000", "-c:a", "pcm_s16le"], 90, 0),
]


def ffmpeg_decode(path):
    info = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=sample_rate,channels",
         "-of", "csv=p=0", path], check=True, capture_output=True, text=True).stdout.strip().split(",")
    sr, ch = int(info[0]), int(info[1])
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-map", "0:a:0", "-f", "f32le", "-"],
                         check=True, capture_output=True).stdout
    return np.frombuffer(raw, "<f4").reshape(-1, ch).T.copy(), sr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("song")
    ap.add_argument("--start", type=float, default=30.0)
    ap.add_argument("--dur", type=float, default=40.0)
    a = ap.parse_args()
    os.makedirs(OUT, exist_ok=True)
    clip = os.path.join(OUT, "_clip.wav")  # trozo sin pérdida del que salen los demás
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-ss", str(a.start), "-t", str(a.dur), "-i", a.song,
                    "-map", "0:a:0", "-c:a", "pcm_f32le", clip], check=True)
    lines = []
    for name, ext, args, thr, lossy in CASES:
        path = os.path.join(OUT, f"{name}.{ext}")
        if args is None:
            shutil.copyfile(a.song, path)
        else:
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", clip, *args, path], check=True)
        x, sr = ffmpeg_decode(path)
        ch = x.shape[0]
        x = np.repeat(x, 2, axis=0) if x.shape[0] == 1 else x[:2]
        y = torch.from_numpy(x)
        if sr != 44100:
            y = AF.resample(y, sr, 44100)
        y.numpy().astype("<f4").tofile(os.path.join(OUT, f"{name}.ref.f32"))
        lines.append(f"{name}.{ext} {thr} {lossy}")
        print(f"{name:14s} {sr:6d} Hz {ch} canales -> {y.shape[1]} muestras a 44,1 kHz")
    os.remove(clip)
    with open(os.path.join(OUT, "lista.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    print(f"OK -> {os.path.abspath(OUT)}")


if __name__ == "__main__":
    main()
