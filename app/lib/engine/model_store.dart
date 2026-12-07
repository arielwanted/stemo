// Descarga de los modelos a `filesDir/models/`, con reanudación y comprobación SHA-256.
//
// Solo se usa `dart:io`; la huella la calcula Android (MessageDigest) por el canal de plataforma.
// Un archivo solo aparece con su nombre final cuando su huella coincide: nunca queda un modelo a medias.
import '../i18n.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class ModelSpec {
  const ModelSpec({
    required this.file,
    required String title,
    required String what,
    this.whatEn,
    this.titleEn,
    required this.bytes,
    required this.sha256,
    required this.url,
    this.mirror,
    this.basic = false,
  }) : titleEs = title,
       whatEs = what;

  final String file, sha256, url;
  final String titleEs, whatEs;
  final String? titleEn, whatEn;
  String get title => tr(titleEs, titleEn ?? titleEs);
  String get what => tr(whatEs, whatEn ?? whatEs);

  /// Segunda fuente por si la principal falla (mismo archivo, misma huella).
  final String? mirror;
  final int bytes;

  /// Imprescindible para separar y ver acordes; el resto es opcional.
  final bool basic;
}

/// Espejo en Hugging Face (respaldo si falla GitHub; mismos archivos y huellas).
const String _mirrorBase =
    'https://huggingface.co/Ariel2222/stemo-models/resolve/main';

const _release =
    'https://github.com/arielwanted/stemo/releases/download/modelos-v1';

/// Los modelos de la app. Si cambia un archivo, cambia su huella (y MODEL_CARDS.md).
const kModels = [
  ModelSpec(
    file: 'htdemucs_fp16w.ort',
    title: 'HTDemucs',
    what: 'Separar · Normal y Completo',
    whatEn: 'Separate · Normal and Full',
    bytes: 93049488,
    sha256: '9f130ca69857a2b2158b79a0fc83474735ef63ca373086c5cbac9f2b06be5ad0',
    url: '$_release/htdemucs_fp16w.ort',
    mirror: '$_mirrorBase/htdemucs_fp16w.ort',
    basic: true,
  ),
  ModelSpec(
    file: 'beat_this_final0_fp16w.ort',
    title: 'Beat This!',
    what: 'Pulsos, compases y metrónomo',
    whatEn: 'Beats, bars and metronome',
    bytes: 43332488,
    sha256: '9166dc1685b3d5f1620429c5a92d4bb7be198bdd26801b929b403277b92399fc',
    url: '$_release/beat_this_final0_fp16w.ort',
    mirror: '$_mirrorBase/beat_this_final0_fp16w.ort',
    basic: true,
  ),
  ModelSpec(
    file: 'htdemucs_6s_fp16w.ort',
    title: 'HTDemucs 6 pistas',
    titleEn: 'HTDemucs 6 stems',
    what: 'Completo · guitarra y piano',
    whatEn: 'Full · guitar and piano',
    bytes: 62437856,
    sha256: '5b8b99b1f0193a2c50132e0f45101f5494a6934863bdacbc75d4cedc3eb7820a',
    url: '$_release/htdemucs_6s_fp16w.ort',
    mirror: '$_mirrorBase/htdemucs_6s_fp16w.ort',
  ),
  ModelSpec(
    file: 'ggml-small-q5_1.bin',
    title: 'Whisper small',
    what: 'Letra de las canciones',
    whatEn: 'Song lyrics',
    bytes: 190085487,
    sha256: 'ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb',
    url: 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin',
  ),
  ModelSpec(
    file: 'htdemucs_int8_matmul.ort',
    title: 'HTDemucs reducido',
    titleEn: 'HTDemucs small',
    what: 'Separar · Rápida',
    whatEn: 'Separate · Fast',
    bytes: 82575872,
    sha256: 'b85f1927668b81da543cf29523ffbf2f8a04a80d45ba612b5ec22aa5a981b26a',
    url: '$_release/htdemucs_int8_matmul.ort',
    mirror: '$_mirrorBase/htdemucs_int8_matmul.ort',
  ),
];

class ModelDownloadException implements Exception {
  const ModelDownloadException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Una descarga en curso; [cancel] la para y conserva lo bajado para reanudar.
class ModelDownload {
  bool _cancelled = false;
  void cancel() => _cancelled = true;
}

class ModelStore {
  ModelStore(this.filesDir, this._platform);
  final String filesDir;
  final MethodChannel _platform;

  Directory get _dir => Directory('$filesDir/models');
  File file(ModelSpec m) => File('${_dir.path}/${m.file}');
  File _part(ModelSpec m) => File('${_dir.path}/${m.file}.part');

  bool installed(ModelSpec m) => file(m).existsSync();

  /// Lo ya bajado de una descarga interrumpida.
  int partial(ModelSpec m) => _part(m).existsSync() ? _part(m).lengthSync() : 0;

  /// En desarrollo se puede apuntar a un servidor propio con `models/base_url.txt`.
  List<String> _urls(ModelSpec m) {
    if (kDebugMode) {
      final o = File('${_dir.path}/base_url.txt');
      if (o.existsSync()) return ['${o.readAsStringSync().trim()}/${m.file}'];
    }
    return [m.url, ?m.mirror];
  }

  /// Baja [m] avisando del progreso (bytes). Lanza [ModelDownloadException] si falla;
  /// devuelve false si se cancela.
  Future<bool> download(
    ModelSpec m,
    ModelDownload handle,
    void Function(int done, int total) onProgress,
  ) async {
    final urls = _urls(m);
    for (var i = 0; i < urls.length; i++) {
      try {
        return await _downloadFrom(m, handle, onProgress, urls[i]);
      } on ModelDownloadException {
        if (handle._cancelled || i == urls.length - 1) rethrow;
        // Falla la fuente principal: se sigue con el espejo.
      }
    }
    return false;
  }

  Future<bool> _downloadFrom(
    ModelSpec m,
    ModelDownload handle,
    void Function(int done, int total) onProgress,
    String url,
  ) async {
    _dir.createSync(recursive: true);
    final part = _part(m);
    var have = part.existsSync() ? part.lengthSync() : 0;
    if (have > m.bytes) {
      part.deleteSync();
      have = 0;
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      if (have < m.bytes) {
        final req = await client.getUrl(Uri.parse(url));
        if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
        final res = await req.close().timeout(const Duration(seconds: 30));
        if (res.statusCode == 200) {
          have = 0; // el servidor no reanuda: se empieza de cero
        } else if (res.statusCode != 206) {
          await res.drain<void>();
          throw ModelDownloadException(
            tr(
              'El servidor respondió ${res.statusCode}',
              'The server replied ${res.statusCode}',
            ),
          );
        }
        final sink = part.openWrite(
          mode: have == 0 ? FileMode.write : FileMode.append,
        );
        try {
          var done = have;
          onProgress(done, m.bytes);
          // Si se corta la red, el timeout evita quedarse colgado para siempre.
          await for (final chunk in res.timeout(const Duration(seconds: 30))) {
            if (handle._cancelled) {
              await sink.flush();
              return false;
            }
            sink.add(chunk);
            done += chunk.length;
            onProgress(done, m.bytes);
          }
        } finally {
          await sink.close();
        }
      }
      if (handle._cancelled) return false;
      if (part.lengthSync() != m.bytes) {
        throw ModelDownloadException(
          tr(
            'La descarga se cortó; vuelve a intentarlo para seguir donde quedó',
            'The download was interrupted; try again to resume',
          ),
        );
      }
      final sum = await _platform.invokeMethod<String>('sha256', {
        'path': part.path,
      });
      if (sum != m.sha256) {
        part.deleteSync(); // corrupto o cambiado: no se reutiliza
        throw ModelDownloadException(
          tr(
            'El archivo no coincide con la huella esperada; se descartó',
            'The file doesn\'t match the expected hash; it was discarded',
          ),
        );
      }
      part.renameSync(file(m).path);
      return true;
    } on SocketException catch (e) {
      throw ModelDownloadException(
        tr('Sin conexión (${e.message})', 'No connection (${e.message})'),
      );
    } on TimeoutException {
      throw ModelDownloadException(
        tr(
          'La conexión no responde; vuelve a intentarlo',
          'The connection isn\'t responding; try again',
        ),
      );
    } on HandshakeException {
      throw ModelDownloadException(
        tr(
          'No se pudo abrir una conexión segura',
          'Couldn\'t open a secure connection',
        ),
      );
    } on FileSystemException catch (e) {
      final full = e.osError?.errorCode == 28; // ENOSPC
      throw ModelDownloadException(
        full
            ? tr(
                'No queda espacio en el teléfono; libera algo y reintenta',
                'No space left on the phone; free some and retry',
              )
            : tr(
                'No se pudo guardar el modelo (${e.message})',
                'Couldn\'t save the model (${e.message})',
              ),
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Quita un modelo instalado (y lo que haya a medias).
  void delete(ModelSpec m) {
    if (file(m).existsSync()) file(m).deleteSync();
    if (_part(m).existsSync()) _part(m).deleteSync();
  }
}
