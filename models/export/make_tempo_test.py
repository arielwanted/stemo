"""Pista sintética de «popurrí» con cambios de tempo y de compás conocidos al milisegundo.

Sirve para medir la cuadrícula de pulsos/compases (Beat This! + BeatGrid de la app) en tramos
que cambian de tempo y compás, como un popurrí. Escribe en ../weights/test/tempo_test/:
  drums.wav, bass.wav, other.wav, vocals.wav (silencio)   pistas ya «separadas» (para os_beats_detect
                                                            y os_chords_detect sin pasar por HTDemucs)
  mezcla.wav                                               la suma, para importarla en el teléfono
  truth.json   {"sections":[{start,end,bpm,meter}], "beats":[...], "downbeats":[...]}

Uso:  .venv/bin/python -I make_tempo_test.py
"""

import json
import os
import wave

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "weights", "test", "tempo_test")
SR = 44100

# (bpm, pulsos por compás, compases, acordes por compás en ciclo); entre tramos, pausa opcional.
# Lo típico de un popurrí: 4/4 alegre → vals 3/4 → corte → 4/4 más rápido → vals rápido →
# balada lenta. Tonos distintos por tramo, como cuando se enlazan canciones.
SECTIONS = [
    (120, 4, 12, ["C", "G", "Am", "F"]),
    (90, 3, 12, ["D", "A", "Bm", "G"]),
    "pausa",
    (140, 4, 14, ["E", "B", "C#m", "A"]),
    (160, 3, 16, ["F", "C", "Dm", "Bb"]),
    (70, 4, 8, ["G", "D", "Em", "C"]),
]
PAUSE = 1.5  # segundos de silencio (el corte entre dos canciones del popurrí)
LEAD = 0.5  # silencio al principio

NOTE = {"C": 0, "C#": 1, "D": 2, "Eb": 3, "E": 4, "F": 5, "F#": 6, "G": 7, "Ab": 8, "A": 9,
        "Bb": 10, "B": 11}


def chord_notes(label):
    rl = 2 if len(label) > 1 and label[1] in "#b" else 1
    root = NOTE[label[:rl]]
    third = 3 if label[rl:] == "m" else 4
    return root, [root, root + third, root + 7]


def hz(midi):
    return 440.0 * 2 ** ((midi - 69) / 12)


rng = np.random.default_rng(7)


def env(n, decay):
    return np.exp(-np.arange(n) / (decay * SR))


def kick(accent):
    n = int(0.35 * SR)
    t = np.arange(n) / SR
    f = 50 + 110 * np.exp(-t / 0.04)
    return (0.9 + 0.3 * accent) * np.sin(2 * np.pi * np.cumsum(f) / SR) * env(n, 0.12)


def snare():
    n = int(0.2 * SR)
    t = np.arange(n) / SR
    body = 0.4 * np.sin(2 * np.pi * 190 * t) * env(n, 0.05)
    noise = 0.5 * rng.standard_normal(n) * env(n, 0.06)
    return body + noise


def hat(open_=False):
    n = int((0.25 if open_ else 0.05) * SR)
    x = rng.standard_normal(n)
    x = np.diff(x, prepend=0)  # paso alto sencillo
    return 0.18 * x * env(n, 0.08 if open_ else 0.015)


def crash():
    n = int(1.2 * SR)
    x = np.diff(rng.standard_normal(n), prepend=0)
    return 0.25 * x * env(n, 0.4)


def tone(freq, dur, decay, harmonics=4):
    n = int(dur * SR)
    t = np.arange(n) / SR
    x = sum(np.sin(2 * np.pi * freq * k * t) / k for k in range(1, harmonics + 1))
    a = np.minimum(1, np.arange(n) / (0.005 * SR))  # sin chasquido al empezar
    return x * a * env(n, decay)


def add(buf, start, x):
    i = int(round(start * SR))
    j = min(len(buf), i + len(x))
    if j > i:
        buf[i:j] += x[: j - i]


def build():
    secs = [s for s in SECTIONS]
    total = LEAD + sum(PAUSE if s == "pausa" else s[2] * s[1] * 60 / s[0] for s in secs) + 2.0
    n = int(total * SR)
    drums, bass, other = np.zeros(n), np.zeros(n), np.zeros(n)
    beats, downs, sections = [], [], []
    t = LEAD
    for s in secs:
        if s == "pausa":
            t += PAUSE
            continue
        bpm, meter, bars, prog = s
        p = 60 / bpm
        start = t
        for b in range(bars):
            label = prog[b % len(prog)]
            root, notes = chord_notes(label)
            bar_t = t
            if b == 0:
                add(drums, bar_t, crash())
            # Acordes (other): un acorde por compás, notas medias. (Probado «um-pa-pa» en los
            # valses, bajo en el 1 y acorde en 2 y 3: el modelo acierta MENOS, 0,63 en vez de 1,00.)
            for m in notes:
                add(other, bar_t, 0.12 * tone(hz(60 + (m % 12)), meter * p, meter * p * 0.6, 5))
            for k in range(meter):
                bt = t + k * p
                beats.append(round(bt, 4))
                if k == 0:
                    downs.append(round(bt, 4))
                # Batería: 4/4 = bombo 1 y 3, caja 2 y 4; 3/4 = bombo 1, caja 2 y 3 (vals).
                if meter == 4:
                    if k in (0, 2):
                        add(drums, bt, kick(k == 0))
                    else:
                        add(drums, bt, snare())
                else:
                    if k == 0:
                        add(drums, bt, kick(True))
                    else:
                        add(drums, bt, 0.7 * snare())
                add(drums, bt, hat())
                if bpm <= 120:
                    add(drums, bt + p / 2, 0.7 * hat())
                # Bajo: raíz en el 1, quinta o raíz en los demás.
                bm = 36 + root if k == 0 else 36 + root + (7 if k % 2 else 0)
                add(bass, bt, 0.35 * tone(hz(bm), p * 0.9, p * 0.5, 3))
            t += meter * p
        sections.append({"start": round(start, 4), "end": round(t, 4), "bpm": bpm, "meter": meter})
    return drums, bass, other, beats, downs, sections, total


def write_wav(path, x):
    x = np.clip(x, -1, 1)
    pcm = (x * 32767).astype("<i2")
    stereo = np.repeat(pcm[:, None], 2, axis=1)
    with wave.open(path, "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(stereo.tobytes())


def main():
    os.makedirs(OUT, exist_ok=True)
    drums, bass, other, beats, downs, sections, total = build()
    mix = drums + bass + other
    peak = np.abs(mix).max() / 0.9
    for name, x in [("drums", drums), ("bass", bass), ("other", other),
                    ("vocals", np.zeros_like(drums)), ("mezcla", mix)]:
        write_wav(os.path.join(OUT, f"{name}.wav"), x / peak)
    with open(os.path.join(OUT, "truth.json"), "w") as f:
        json.dump({"length": round(total, 3), "sections": sections, "beats": beats,
                   "downbeats": downs}, f, indent=1)
    print(f"{total:.1f} s, {len(beats)} pulsos, {len(downs)} compases -> {OUT}")
    for s in sections:
        print(f"  {s['start']:6.2f}–{s['end']:6.2f}  {s['bpm']} BPM  {s['meter']}/4")


if __name__ == "__main__":
    main()
