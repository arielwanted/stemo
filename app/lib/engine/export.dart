// Sacar de la app la mezcla o las pistas sueltas (WAV). Los destinos los elige el usuario
// con el selector del sistema (MainActivity.kt), sin permisos.
import '../i18n.dart';

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'openstems_ffi.dart';
import 'stem_player.dart';

abstract final class Export {
  static const _platform = MethodChannel('open_stems/platform');

  /// Hay una exportación en marcha (sigue aunque se salga del mezclador).
  static final busy = ValueNotifier(false);

  /// [gains] va en el orden del motor (índice de [Stem]). [frames] es la duración de la
  /// canción en muestras. Devuelve el aviso para el usuario, o null si canceló.
  static Future<String?> mix({
    required String title,
    required String stemsDir,
    required String filesDir,
    required List<double> gains,
    required double tempo,
    required double pitch,
    required int frames,
  }) => _run(() async {
    // El temporal y la copia final suelen compartir almacenamiento: hace falta el doble.
    final need = (frames / tempo * 4 * 2).round() + 50 * (1 << 20);
    final free = await _platform.invokeMethod<int>('freeSpace');
    if (free != null && free < need) {
      return tr(
        'Falta espacio: libera unos ${(need - free) ~/ (1 << 20) + 1} MB',
        'Not enough space: free about ${(need - free) ~/ (1 << 20) + 1} MB',
      );
    }
    final uri = await _platform.invokeMethod<String>('createDocument', {
      'name': tr('$title - mezcla.wav', '$title - mix.wav'),
    });
    if (uri == null) return null;
    final temp = File('$filesDir/export-mezcla.wav');
    var saved = false;
    try {
      final error = await _render(stemsDir, gains, tempo, pitch, temp.path);
      if (error != null) {
        return tr('No se pudo exportar: $error', 'Couldn\'t export: $error');
      }
      await _platform.invokeMethod<void>('copyToUri', {
        'path': temp.path,
        'uri': uri,
      });
      saved = true;
      return tr('Mezcla guardada', 'Mix saved');
    } finally {
      if (!saved) {
        await _platform.invokeMethod<void>('deleteDocument', {'uri': uri});
      }
      if (temp.existsSync()) temp.deleteSync();
    }
  });

  /// `<título> - <pista>.wav`. En una secuencia la pista va numerada, para que al reabrir la
  /// carpeta salgan en el mismo orden.
  static String stemFileName(String title, Stem s) {
    final label = s.label.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final order = s.isTrack ? '${'${s.index + 1}'.padLeft(2, '0')} ' : '';
    return '$title - $order$label.wav';
  }

  /// Copia cada pista con [stemFileName] en la carpeta elegida.
  static Future<String?> stems({
    required String title,
    required String stemsDir,
    required List<Stem> stems,
  }) => _run(() async {
    final n = await _platform.invokeMethod<int>('exportFiles', {
      'files': [
        for (final s in stems)
          {'path': '$stemsDir/${s.name}.wav', 'name': stemFileName(title, s)},
      ],
    });
    return n == null ? null : tr('$n pistas guardadas', '$n stems saved');
  });

  static Future<String?> _run(Future<String?> Function() task) async {
    if (busy.value) {
      return tr(
        'Ya hay una exportación en marcha',
        'An export is already running',
      );
    }
    busy.value = true;
    try {
      return await task();
    } on PlatformException catch (e) {
      return tr(
        'No se pudo exportar: ${e.message}',
        'Couldn\'t export: ${e.message}',
      );
    } on FileSystemException catch (e) {
      return tr(
        'No se pudo exportar: ${e.message}',
        'Couldn\'t export: ${e.message}',
      );
    } finally {
      busy.value = false;
    }
  }

  // Aparte para que el cierre del Isolate solo capture datos enviables.
  static Future<String?> _render(
    String stemsDir,
    List<double> gains,
    double tempo,
    double pitch,
    String out,
  ) => Isolate.run(() {
    final lib = OpenStemsLib.load();
    const errLen = 512;
    final err = calloc<Uint8>(errLen).cast<Utf8>();
    final dir = stemsDir.toNativeUtf8();
    final path = out.toNativeUtf8();
    final g = calloc<Float>(gains.length);
    try {
      g.asTypedList(gains.length).setAll(0, gains);
      final r = lib.mixExport(
        dir,
        g,
        gains.length,
        tempo,
        pitch,
        path,
        err,
        errLen,
      );
      return r == OsResult.ok ? null : err.toDartString();
    } finally {
      calloc.free(err);
      calloc.free(dir);
      calloc.free(path);
      calloc.free(g);
    }
  });
}
