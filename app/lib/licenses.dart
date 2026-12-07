import 'i18n.dart';

import 'package:flutter/foundation.dart';

const _mit =
    'Permission is hereby granted, free of charge, to any person obtaining a copy of this software and '
    'associated files (the "Software"), to deal in the Software without restriction, including without '
    'limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies '
    'of the Software, subject to the following conditions: the copyright notice and this permission notice '
    'shall be included in all copies or substantial portions of the Software.\n\n'
    'THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT '
    'LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. '
    'IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY.';

String _src(String url) => tr(
  'Código fuente y texto completo de la licencia: $url',
  'Source code and full license text: $url',
);

/// Avisos de los componentes nativos y de los modelos, que Flutter no ve por sí solo.
void registerNativeLicenses() {
  LicenseRegistry.addLicense(() async* {
    // Se crean al abrir la página, con el idioma elegido en ese momento.
    final items = <(String, String)>[
      (
        tr(
          'HTDemucs / Demucs (Meta) · modelo de separación',
          'HTDemucs / Demucs (Meta) · separation model',
        ),
        'MIT License.\n\n$_mit\n\n'
            'https://github.com/facebookresearch/demucs',
      ),
      (
        tr(
          'Beat This! (CPJKU, JKU Linz) · pulsos y compases',
          'Beat This! (CPJKU, JKU Linz) · beats and bars',
        ),
        'MIT License.\n\n$_mit\n\nhttps://github.com/CPJKU/beat_this',
      ),
      (
        'ONNX Runtime (Microsoft)',
        'MIT License.\n\n$_mit\n\nhttps://github.com/microsoft/onnxruntime',
      ),
      (
        tr(
          'whisper.cpp / ggml y modelo Whisper (OpenAI) · letra',
          'whisper.cpp / ggml and Whisper model (OpenAI) · lyrics',
        ),
        'MIT License.\n\n$_mit\n\n'
            'https://github.com/ggml-org/whisper.cpp\nhttps://github.com/openai/whisper',
      ),
      (
        tr('SoundTouch · tempo y tono', 'SoundTouch · tempo and pitch'),
        tr(
          'GNU Lesser General Public License v2.1. Enlazado de forma estática; '
              'Stemo es GPL-3.0 y publica todo su código, de modo que puede recompilarse con otra '
              'versión de SoundTouch.\n\n${_src('https://codeberg.org/soundtouch/soundtouch')}',
          'GNU Lesser General Public License v2.1. Statically linked; Stemo is GPL-3.0 and publishes all its code, so it can be rebuilt with another version of SoundTouch.\n\n${_src('https://codeberg.org/soundtouch/soundtouch')}',
        ),
      ),
      (
        tr(
          'Chordino / NNLS-Chroma (Matthias Mauch, QMUL) · acordes',
          'Chordino / NNLS-Chroma (Matthias Mauch, QMUL) · chords',
        ),
        tr(
          'GNU General Public License v2 o posterior.\n\n'
              '${_src('https://github.com/c4dm/nnls-chroma')}\n'
              'Parche aplicado: engine/tools/patches/nnls-chroma-sin-boost.patch en el repositorio de Stemo.',
          'GNU General Public License v2 or later.\n\n${_src('https://github.com/c4dm/nnls-chroma')}\nPatch applied: engine/tools/patches/nnls-chroma-sin-boost.patch in the Stemo repository.',
        ),
      ),
      (
        'Vamp Plugin SDK (Chris Cannam, QMUL)',
        tr(
          'Licencia tipo MIT con aviso propio de QMUL; no se usan los nombres de QMUL ni de '
              'Chris Cannam para promocionar esta aplicación.\n\n'
              'https://github.com/vamp-plugins/vamp-plugin-sdk',
          'MIT-style license with QMUL\'s own notice; the names of QMUL and Chris Cannam are not used to promote this app.\n\nhttps://github.com/vamp-plugins/vamp-plugin-sdk',
        ),
      ),
    ];
    for (final (title, text) in items) {
      yield LicenseEntryWithLineBreaks([title], text);
    }
  });
}
