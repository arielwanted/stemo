<p align="center"><img src="docs/icono.svg" width="128" alt="Stemo"></p>

# Stemo

**English** · [Español](README.es.md)

A **free, open-source** Android app that splits a song into stems (vocals, drums, bass, other) **on your phone**,
so you can practise with them: mute or turn up each track, and change tempo and key.
And to **play live with backing tracks**, with the click in your own headphones.

A free alternative to apps like Moises. Stemo is an independent project, not affiliated with Moises.

> The app is available in **English and Spanish**. A few error messages are still in Spanish only.

<p align="center">
  <img src="docs/capturas/stemo-1-canciones.png" width="23%" alt="Your songs">
  <img src="docs/capturas/stemo-2-mezcla.png" width="23%" alt="Mixer">
  <img src="docs/capturas/stemo-3-letra.png" width="23%" alt="Lyrics with chords">
  <img src="docs/capturas/stemo-4-acordes.png" width="23%" alt="Chords by bar">
  <img src="docs/capturas/stemo-5-diagramas.png" width="23%" alt="Guitar diagrams">
  <img src="docs/capturas/stemo-6-envivo.png" width="23%" alt="Live: split output">
  <img src="docs/capturas/stemo-7-opciones.png" width="23%" alt="Song options">
</p>

## Principles

- **Everything stays on the phone.** Your song never leaves the device: no server, no account, no ads.
- **Really open source.** GPL-3.0: anyone can use, study and improve it, but nobody may publish a closed version.
- **Openly available models.** Separation uses [HTDemucs](https://github.com/facebookresearch/demucs) (MIT).

## What it does

- Splits a song into **4 tracks** (vocals, drums, bass, other), or **6** in full mode (adds guitar and piano).
- Mixer with mute / solo / volume per track, independent **tempo and pitch**, loops, and a metronome that follows the real beats.
- **WAV export**: the mix exactly as it sounds, or the separate tracks, to any folder you choose.
- A warning before separating on phones with little memory.
- **Chords** with diagrams and time-synced **lyrics**.
- Every song **remembers its mix**: volumes, mutes, tempo and key.
- **Open already separated songs** from a folder (vocals, drums, bass and other; guitar and piano optional).
  Takes audio such as MP3 or WAV; the app converts it on import.
- **Multitrack sequences:** open a folder with the tracks of one song (2 to 32), with their names
  and their own mix. Click and guide tracks start at 0 for the audience.

## Play live with backing tracks

Use Stemo as a **multitrack / backing track player** at rehearsal, at church or on stage:

- **Split output:** your headphones on the left (with the click); the audience on the right, mono and with no click.
- Each track has its **own level on each side**: take out whatever your band is going to play.
- The screen stays on while split output is enabled.

You need a Y cable that splits the left and right channels. Soundcheck before you play.

| Mode (name in the app) | What it does |
|---|---|
| Rápida (fast) | Smaller int8 model: about 13 % faster, barely audible difference |
| Normal (default) | HTDemucs, 4 tracks |
| Completo (full) | HTDemucs, then HTDemucs 6s on "other": 6 tracks |

## Requirements

Separation is heavy, so the app targets **upper mid-range phones** (Android 8.0 or later).

| | Recommended | Rough minimum |
|---|---|---|
| CPU | upper mid-range arm64 (2021 or later) | arm64 |
| RAM | 8 GB | 6 GB (may fail with less) |

**Storage:** the APK is about 120 MB. The AI models are **not inside the APK**: the app downloads them
(Ajustes → Modelos), with resume and SHA-256 verification. They range from 43 to 190 MB each, about 470 MB for all of them.
Separated songs take extra space. Details in [MODEL_CARDS.md](MODEL_CARDS.md) (Spanish).

On low-end phones a song may take many minutes or not work at all.

## Install

APK in [Releases](../../releases). Google Play is coming.

## Want to be a tester?

Google Play requires a closed test before publishing. If you play an instrument and have a recent Android phone
(arm64, 6 GB RAM or more), **[fill in this form](https://docs.google.com/forms/d/e/1FAIpQLSf67o5iaTAZqMEDOO4m5TRpGRbwb_Kb-J2zJmZQbk-JAz-pQQ/viewform)** with your Google Play account email.
Only the project author sees your email, and it is used only for the test. Thank you.

## Status

First version in preparation. It works end to end on a real phone (separate, mix, chords, lyrics),
but it still needs to be measured on more devices.

## Build from source

You need Linux, Flutter 3.47.7, the Android SDK with NDK `28.2.13676358` and CMake `3.22.1`.

```bash
for dep in ort soundtouch chordino whisper; do bash engine/tools/fetch_$dep.sh; done
bash engine/tools/build_android.sh arm64-v8a x86_64
bash engine/tools/copy_jnilibs.sh
cd app && flutter build apk --release
```

To sign your own release, create `app/android/key.properties` (kept out of git).

### Export the model

```bash
cd models/export
uv venv && uv pip install -r requirements.lock.txt
.venv/bin/python export_htdemucs.py                 # creates and verifies ../weights/htdemucs.onnx
.venv/bin/python quantize_htdemucs.py SONG.mp3      # fp16w / int8_matmul variants
```

Weights are generated in `models/weights/`, which is not committed.

## Repository layout

```
app/             Flutter app
engine/          native C++ engine (audio, STFT, inference)
models/export/   Python scripts to export and quantise the models
docs/            documentation
```

## Contributing, security and privacy

[CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md) · [Privacy policy](https://doc-hosting.flycricket.io/stemo/fbfd67a0-71f8-47da-ae33-7407fced4ac3/privacy)

## Support the project

Stemo is free and will stay free. If it helps you, you can buy me a coffee on [Ko-fi](https://ko-fi.com/arielwanted).

## License

[GPL-3.0](LICENSE). Third-party libraries and models: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

**Name and icon.** The GPL-3.0 covers the code. It does not grant rights to the name “Stemo” or its icon, which are reserved. If you distribute a modified version or your own build of this app, use a different name and icon, and do not suggest that it is the official app or that its author endorses it.
