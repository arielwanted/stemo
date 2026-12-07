// Acordes de una canción: chords.json junto a las pistas (lo escribe os_chords_detect, Chordino).
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'openstems_ffi.dart';

class ChordEvent {
  const ChordEvent(this.time, this.label, this.notes);
  final double time; // segundos
  final String label; // "C", "Am7", "G/B"; "N" = sin acorde
  final List<int> notes; // MIDI

  bool get isNone => label == 'N';
}

/// Cuánto detalle se muestra: solo mayor/menor, con séptimas, o todo lo que da Chordino.
enum ChordLevel { triads, sevenths, all }

class _Seg {
  _Seg(this.ev, this.end);
  ChordEvent ev;
  double end;
  double get dur => end - ev.time;
}

/// Reduce un nombre de Chordino ("Am7b5", "C6/E", "Ddim") al vocabulario de [level]:
/// sin bajo; dim y m7b5 → menor; aug y 6 → mayor; con séptimas se quedan 7, m7 y maj7.
String simplifyChord(String label, ChordLevel level) {
  if (level == ChordLevel.all || label == 'N' || label.isEmpty) return label;
  final slash = label.indexOf('/');
  final main = slash < 0 ? label : label.substring(0, slash);
  final rl = main.length >= 2 && (main[1] == '#' || main[1] == 'b') ? 2 : 1;
  final root = main.substring(0, rl);
  final q = main.substring(rl);
  if (level == ChordLevel.sevenths && (q == '7' || q == 'm7' || q == 'maj7')) {
    return root + q;
  }
  final minor =
      (q.startsWith('m') && !q.startsWith('maj')) || q.startsWith('dim');
  return minor ? '${root}m' : root;
}

/// Tono de la canción: raíz (0 = do) y modo.
class MusicKey {
  const MusicKey(this.root, this.minor);
  final int root;
  final bool minor;

  /// Notas de la escala (menor natural en modo menor).
  Set<int> get scale => {
    for (final d
        in minor ? const [0, 2, 3, 5, 7, 8, 10] : const [0, 2, 4, 5, 7, 9, 11])
      (root + d) % 12,
  };

  /// ¿La tríada [t] cabe en el tono? En menor se admite la sensible (7.ª elevada) solo
  /// en los acordes que la llevan: el V mayor y el vii (en re menor, A y C#dim → C#m).
  bool fits(List<int> t) {
    final sc = scale;
    if (t.every(sc.contains)) return true;
    if (!minor) return false;
    final deg = (t[0] - root) % 12;
    if (deg != 7 && deg != 11) return false;
    sc.add((root + 11) % 12);
    return t.every(sc.contains);
  }

  /// «Dm», «F»: mismo formato que los acordes, para que [transposeChord] le sirva.
  String get label => _sharp[root] + (minor ? 'm' : '');

  @override
  bool operator ==(Object other) =>
      other is MusicKey && other.root == root && other.minor == minor;
  @override
  int get hashCode => root * 2 + (minor ? 1 : 0);
  @override
  String toString() => label;
}

/// Notas (0–11) de la tríada de un acorde ya simplificado; null si no se entiende.
List<int>? _triad(String label) {
  if (label.isEmpty || label == 'N') return null;
  final rl = label.length >= 2 && (label[1] == '#' || label[1] == 'b') ? 2 : 1;
  final root = _pc[label.substring(0, rl)];
  if (root == null) return null;
  final q = label.substring(rl);
  final third = (q.startsWith('m') && !q.startsWith('maj')) ? 3 : 4;
  return [root, (root + third) % 12, (root + 7) % 12];
}

/// Acorde sencillo dentro de [key]: si no cabe, se cambia mayor ↔ menor cuando así cabe
/// (Bbm → Bb en re menor). Se respetan las dominantes secundarias: un mayor que va a un
/// acorde del tono (D → Gm, E → Am en re menor). Lo demás (B en re menor) se deja igual,
/// para que lo funda o lo conserve el filtro por duración.
String _fitToKey(String label, MusicKey key) {
  final t = _triad(label);
  if (t == null || key.fits(t)) return label;
  final minor = (t[1] - t[0]) % 12 == 3;
  if (!minor) {
    final target = (t[0] + 5) % 12;
    bool fitsOn(int third) =>
        key.fits([target, (target + third) % 12, (target + 7) % 12]);
    if (key.scale.contains(target) && (fitsOn(3) || fitsOn(4))) return label;
  }
  final flipped = [t[0], (t[0] + (minor ? 4 : 3)) % 12, t[2]];
  if (!key.fits(flipped)) return label;
  final rl = label.length >= 2 && (label[1] == '#' || label[1] == 'b') ? 2 : 1;
  final root = label.substring(0, rl);
  return minor ? root : '${root}m';
}

/// Tono más probable: el que deja dentro de su escala más tiempo de acordes, con un
/// extra por el tiempo en su tónica (separa re menor de fa mayor).
MusicKey? _estimateKey(List<_Seg> segs) {
  MusicKey? best;
  var bestScore = 0.0;
  for (var r = 0; r < 12; r++) {
    for (final minor in const [false, true]) {
      final k = MusicKey(r, minor);
      var score = 0.0;
      for (final s in segs) {
        final t = _triad(s.ev.label);
        if (t == null) continue;
        if (k.fits(t)) score += s.dur;
        if (t[0] == r && (t[1] - r) % 12 == (minor ? 3 : 4)) score += s.dur / 2;
      }
      if (score > bestScore) {
        bestScore = score;
        best = k;
      }
    }
  }
  return best;
}

class ChordChart {
  ChordChart(this.chords, this.length, {this.key});

  final List<ChordEvent> chords;
  final double length; // segundos

  /// Tono deducido (solo en las versiones simplificadas).
  final MusicKey? key;

  static ChordChart parse(String json) {
    final m = jsonDecode(json) as Map<String, Object?>;
    final list = (m['chords'] as List? ?? const [])
        .cast<Map<String, Object?>>()
        .map(
          (c) => ChordEvent(
            (c['t'] as num).toDouble(),
            c['label'] as String,
            (c['notes'] as List? ?? const [])
                .cast<num>()
                .map((n) => n.toInt())
                .toList(),
          ),
        )
        .toList();
    return ChordChart(list, (m['length'] as num?)?.toDouble() ?? 0);
  }

  /// Índice del acorde que suena en [sec] (-1 antes del primero).
  int indexAt(double sec) {
    var lo = 0, hi = chords.length - 1, found = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (chords[mid].time <= sec) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return found;
  }

  bool get isEmpty => chords.every((c) => c.isNone);

  /// Versión para tocar: nombres reducidos a [level] y sin acordes de menos de [minSec]
  /// (Chordino marca muchos de paso: en Jericó, 81 de 182 duraban < 1 s). Los cortos se
  /// funden con el vecino más largo, o con los dos si son el mismo acorde (A x A → A).
  /// También se funden los acordes fuera del tono que duran menos de [outSec] y suman
  /// menos del 5 % de la canción (en re menor, un Ebm de 1,5 s); los que se repiten
  /// (préstamos, modulaciones) se quedan.
  ChordChart simplified(
    ChordLevel level, {
    double minSec = 1.0,
    double outSec = 3.0,
  }) {
    if (level == ChordLevel.all) return this;
    final segs = <_Seg>[];
    for (var i = 0; i < chords.length; i++) {
      final c = chords[i];
      final end = i + 1 < chords.length ? chords[i + 1].time : length;
      final label = simplifyChord(c.label, level);
      if (segs.isNotEmpty && segs.last.ev.label == label) {
        segs.last.end = end;
      } else {
        segs.add(_Seg(ChordEvent(c.time, label, c.notes), end));
      }
    }
    final key = _estimateKey(segs);
    if (key != null && level == ChordLevel.triads) {
      // Sencillos: cada acorde dentro del tono (Bbm → Bb en re menor).
      final fitted = <_Seg>[];
      for (final s in segs) {
        final label = _fitToKey(s.ev.label, key);
        if (fitted.isNotEmpty && fitted.last.ev.label == label) {
          fitted.last.end = s.end;
        } else {
          s.ev = ChordEvent(s.ev.time, label, s.ev.notes);
          fitted.add(s);
        }
      }
      segs
        ..clear()
        ..addAll(fitted);
    }
    final total = <String, double>{};
    var sum = 0.0;
    for (final s in segs) {
      if (s.ev.isNone) continue;
      total[s.ev.label] = (total[s.ev.label] ?? 0) + s.dur;
      sum += s.dur;
    }
    bool stray(_Seg s) {
      if (key == null || s.dur >= outSec) return false;
      final t = _triad(s.ev.label);
      return t != null && !key.fits(t) && total[s.ev.label]! < 0.05 * sum;
    }

    // Primero los de fuera de tono, juzgados por lo que duran ellos: si se fundieran antes
    // los cortos, un acorde de paso (B de 0,6 s entre Bb y C) se comería a sus vecinos y
    // pasaría de 3 s.
    _mergeWhile(segs, stray);
    _mergeWhile(segs, (s) => s.dur < minSec);
    return ChordChart([for (final s in segs) s.ev], length, key: key);
  }

  /// Funde, del más corto al más largo, los tramos que cumplen [bad] con un vecino.
  static void _mergeWhile(List<_Seg> segs, bool Function(_Seg) bad) {
    while (segs.length > 1) {
      var k = -1;
      for (var i = 0; i < segs.length; i++) {
        if (bad(segs[i]) && (k < 0 || segs[i].dur < segs[k].dur)) {
          k = i;
        }
      }
      if (k < 0) break;
      final prev = k > 0 ? segs[k - 1] : null;
      final next = k + 1 < segs.length ? segs[k + 1] : null;
      if (prev != null && next != null && prev.ev.label == next.ev.label) {
        prev.end = next.end;
        segs.removeRange(k, k + 2);
      } else if (next == null || (prev != null && prev.dur >= next.dur)) {
        prev!.end = segs[k].end;
        segs.removeAt(k);
      } else {
        // El siguiente es más largo: el corto suele ser su llegada adelantada.
        next.ev = ChordEvent(segs[k].ev.time, next.ev.label, next.ev.notes);
        segs.removeAt(k);
      }
    }
  }

  /// Lee `chords.json` o, si no está, lo calcula en otro Isolate. [progress] va de 0 a 1.
  static Future<ChordChart> load(
    String stemsDir, {
    ValueNotifier<double>? progress,
  }) async {
    final file = File('$stemsDir/chords.json');
    try {
      return parse(await file.readAsString());
    } on FileSystemException {
      // Todavía no se ha analizado.
    } on FormatException {
      // Archivo dañado: se vuelve a calcular.
    }
    final prog = calloc<Float>();
    final poll = Timer.periodic(const Duration(milliseconds: 200), (_) {
      progress?.value = prog.value.clamp(0.0, 1.0);
    });
    try {
      final error = await _detect(stemsDir, file.path, prog.address);
      if (error != null) throw StateError(error);
      progress?.value = 1;
      return parse(await file.readAsString());
    } finally {
      poll.cancel();
      calloc.free(prog);
    }
  }
}

/// En función aparte: el cierre que va al Isolate solo debe ver valores que se puedan enviar.
Future<String?> _detect(String stemsDir, String jsonPath, int progressAddr) =>
    Isolate.run(() {
      final lib = OpenStemsLib.load();
      const errLen = 512;
      final err = calloc<Uint8>(errLen).cast<Utf8>();
      final dir = stemsDir.toNativeUtf8();
      final out = jsonPath.toNativeUtf8();
      try {
        final rc = lib.chordsDetect(
          dir,
          out,
          Pointer<Float>.fromAddress(progressAddr),
          err,
          errLen,
        );
        return rc == OsResult.ok ? null : err.toDartString();
      } finally {
        calloc.free(err);
        calloc.free(dir);
        calloc.free(out);
      }
    }, debugName: 'acordes');

const _sharp = [
  'C',
  'C#',
  'D',
  'Eb',
  'E',
  'F',
  'F#',
  'G',
  'Ab',
  'A',
  'Bb',
  'B',
];
const _pc = {
  'C': 0,
  'C#': 1,
  'Db': 1,
  'D': 2,
  'D#': 3,
  'Eb': 3,
  'E': 4,
  'Fb': 4,
  'E#': 5,
  'F': 5,
  'F#': 6,
  'Gb': 6,
  'G': 7,
  'G#': 8,
  'Ab': 8,
  'A': 9,
  'A#': 10,
  'Bb': 10,
  'B': 11,
  'Cb': 11,
  'B#': 0,
};

String _shiftNote(String note, int semis) {
  final pc = _pc[note];
  if (pc == null) return note;
  return _sharp[(pc + semis) %
      12]; // % de Dart nunca es negativo con divisor positivo
}

/// Nombre del acorde subido o bajado [semis] semitonos (raíz y bajo tras «/»).
String transposeChord(String label, int semis) {
  if (semis == 0 || label == 'N' || label.isEmpty) return label;
  String root(String s) => s.length >= 2 && (s[1] == '#' || s[1] == 'b')
      ? s.substring(0, 2)
      : s.substring(0, 1);
  final slash = label.indexOf('/');
  final main = slash < 0 ? label : label.substring(0, slash);
  final r = root(main);
  var out = _shiftNote(r, semis) + main.substring(r.length);
  if (slash >= 0) {
    final bass = label.substring(slash + 1);
    if (bass.isNotEmpty) {
      final b = root(bass);
      out += '/${_shiftNote(b, semis)}${bass.substring(b.length)}';
    }
  }
  return out;
}
