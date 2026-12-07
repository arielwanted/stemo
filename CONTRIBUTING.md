# Contributing to Stemo

Thank you for helping. Issues and pull requests are welcome in **English or Spanish**
(puedes escribir en español).

## Reporting a bug

Open an issue with your phone model, RAM, Android version, app version, the quality mode, the song length
and what happened. Do not attach copyrighted audio, and never post your email address
(testers: use the form linked in the README).

## Setting up

See "Build from source" in the [README](README.md).

## Before a pull request

For the Flutter app (CI runs these):

```bash
cd app
flutter pub get
dart format lib test
flutter analyze
flutter test
```

For the C++ engine (CI does **not** build it, so please run this yourself):

```bash
for dep in ort soundtouch chordino whisper; do bash engine/tools/fetch_$dep.sh; done
cmake -S engine -B engine/build -DCMAKE_BUILD_TYPE=Release
cmake --build engine/build -j
ctest --test-dir engine/build -R 'mixer|wav_malformado|chords_synth'
```

Those three tests need no model files. The rest need weights and reference data in `models/weights/`,
generated with the scripts in `models/export/`. Say in the pull request which tests you ran and on which phone.

## Ground rules

- **Nothing leaves the phone.** No analytics, ads, crash-reporting services or accounts. The network is used
  only to download models.
- **Licences.** Record any new library or model in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)
  before adding it. It must be GPL-3.0 compatible.
- **No audio in the repository**, and no keys or passwords.
- The app is in Spanish and English: write every new text with `tr(es, en)` (`app/lib/i18n.dart`). Keep it clear and friendly.
- For a large change, open an issue first so we can agree on it.

By contributing you agree that your work is published under [GPL-3.0](LICENSE).
