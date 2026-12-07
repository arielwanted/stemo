# Licencias de terceros

Stemo se distribuye bajo GPL-3.0. Todas las piezas de terceros tienen licencias compatibles con ella.
Al añadir una biblioteca o un modelo nuevo, anótalo aquí **antes** de integrarlo.

## En uso

| Componente | Uso | Licencia | Origen |
|---|---|---|---|
| Demucs / HTDemucs (código y pesos preentrenados) | Modelo de separación | MIT | https://github.com/facebookresearch/demucs |
| ONNX / ONNX Runtime 1.32.0 | Exportación e inferencia | MIT | NuGet `Microsoft.ML.OnnxRuntime` · PyPI `onnxruntime` (`engine/tools/fetch_ort.sh`) |
| ONNX Runtime Android 1.32.0 | Inferencia en Android | MIT | Maven Central `com.microsoft.onnxruntime:onnxruntime-android` (`engine/tools/fetch_ort.sh`) |
| SoundTouch 2.4.1 | Tempo y tono del mezclador (compilado estático en `libopenstems.so`) | LGPL-2.1 | https://codeberg.org/soundtouch/soundtouch, commit `0047e0b1ecfceb041348579119bf79b73a322a3a` (`engine/tools/fetch_soundtouch.sh`) |
| NNLS-Chroma / Chordino (Matthias Mauch, QMUL) | Reconocimiento de acordes (estático en el motor) | GPL-2.0 o posterior | https://github.com/c4dm/nnls-chroma, commit `4c5f214a75cb354f8d8c933e161377c5b4d83713` + parche `engine/tools/patches/nnls-chroma-sin-boost.patch` (`engine/tools/fetch_chordino.sh`) |
| Vamp Plugin SDK 2.10 (Chris Cannam, QMUL) | Aloja Chordino (ventana + FFT de entrada) | Tipo MIT (aviso propio de QMUL) | https://github.com/vamp-plugins/vamp-plugin-sdk, tag `vamp-plugin-sdk-v2.10`, commit `67adfc2bf9486912a0fce5123cf54360ea2678bc` |
| Beat This! (CPJKU, JKU Linz), modelo `final0` | Pulsos y tiempos fuertes (log-mel, troceo y posproceso reescritos en C++) | MIT (código y pesos) | https://github.com/CPJKU/beat_this, commit `b95c8ab0c58c2d9fcfd40508ae8dffbc05ac4f5c`; pesos `final0.ckpt` (SHA-256 `8c328b45…8331`) de su servidor (`models/export/export_beat_this.py`) |
| whisper.cpp v1.9.6 + ggml (ggml-org) | Letra: reconocimiento de voz con tiempos por palabra (compilado estático en `libopenstems.so`, sin OpenMP) | MIT | https://github.com/ggml-org/whisper.cpp, commit `96ec4d9823e9d0211944172da35f9f29134af990` (`engine/tools/fetch_whisper.sh`) |
| Whisper small (OpenAI), `ggml-small-q5_1.bin` | Modelo de la letra | MIT (código y pesos) | https://huggingface.co/ggerganov/whisper.cpp (SHA-256 `ae85e4a9…11bb`) |
| Flutter | Interfaz | BSD-3-Clause | https://github.com/flutter/flutter |
| PyTorch | Solo en la exportación (no se distribuye) | BSD-3-Clause | https://github.com/pytorch/pytorch |

## Previstas (aún sin integrar)

Ninguna por ahora.

## Notas de compatibilidad

- **LGPL-2.1 → GPL-3.0:** compatible. SoundTouch va enlazado estático; la LGPL se cumple porque todo Stemo es
  GPL con su código publicado (cualquiera puede recompilar con otra versión de SoundTouch). Se compila sin cambios
  en su código, solo con `SOUNDTOUCH_FLOAT_SAMPLES`, `SOUNDTOUCH_PREVENT_CLICK_AT_RATE_CROSSOVER` y NEON en arm64.
- **MIT / BSD:** hay que conservar sus avisos de copyright; se incluirán en la pantalla «Licencias» de la app.
- **GPL-2.0+ → GPL-3.0:** compatible por la cláusula «o posterior». Chordino se compila con un parche (publicado en
  el repo) que quita Boost y la lectura de `chord.dict`: se usa siempre su diccionario interno.
- **Vamp SDK:** su licencia prohíbe usar los nombres de QMUL / Chris Cannam para promocionar la app; solo se citan
  en «Licencias».
- **Descartado: pesos de BTC** (jayg996/BTC-ISMIR19): el código es MIT, pero los pesos no tienen licencia y se
  entrenaron con anotaciones no comerciales (Isophonics, UsPop2002, Robbie Williams).
