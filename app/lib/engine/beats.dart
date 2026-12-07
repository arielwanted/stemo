// Pulsos y compases de una canción: beats.json junto a las pistas (lo escribe os_beats_detect,
// Beat This!).
import '../i18n.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'chords.dart';
import 'openstems_ffi.dart';

/// Archivo del modelo de pulsos en `filesDir/models/`.
const beatModelFile = 'beat_this_final0_fp16w.ort';

/// Un pulso dentro de un compás, para la cuadrícula de acordes: [chord] solo si en ese
/// pulso entra un acorde (o es el primero del compás); si no, null (casilla vacía).
class BeatSlot {
  const BeatSlot(this.time, this.chord);
  final double time; // segundos
  final ChordEvent? chord;
}

/// Un compás: de un tiempo fuerte al siguiente (el primero puede ser una anacrusa).
class Bar {
  const Bar(this.start, this.end, this.beats);
  final double start, end; // segundos
  final int beats; // pulsos dentro del compás
}

/// Cambio de compás puesto a mano: desde el pulso más cercano a [at] (el «1» que marcó
/// el usuario), un tiempo fuerte cada [beats] pulsos, hasta la marca siguiente.
class MeterMark {
  const MeterMark(this.at, this.beats);
  final double at; // segundos
  final int beats;

  Map<String, Object> toJson() => {'t': at, 'beats': beats};
}

class BeatGrid {
  /// [downbeats] son los tiempos fuertes del modelo; se regularizan por tramos de compás
  /// fijo (un popurrí puede pasar de 4/4 a 3/4) porque el modelo a veces marca uno cada
  /// 2 pulsos o se salta alguno. Las [marks] del usuario mandan sobre lo calculado.
  factory BeatGrid(
    List<double> beats,
    List<double> downbeats,
    double bpm,
    double length, {
    List<MeterMark> marks = const [],
  }) {
    beats = _steadyTempo(beats);
    final meter = _meter(beats, downbeats);
    if (meter == 0) {
      return BeatGrid._(beats, downbeats, bpm, length, 0, marks);
    }
    final (downs, main) = _steady(beats, downbeats, {3, 4, meter});
    return BeatGrid._(beats, downs, bpm, length, main, marks);
  }

  BeatGrid._(
    this.beats,
    this.autoDownbeats,
    this.bpm,
    this.length,
    this.autoMeter,
    List<MeterMark> marks,
  ) : marks = List.unmodifiable(
        <MeterMark>[...marks]..sort((a, b) => a.at.compareTo(b.at)),
      ) {
    downbeats = _applyMarks(beats, autoDownbeats, this.marks);
    bars = _bars(beats, downbeats, length);
    meter = this.marks.isEmpty ? autoMeter : _mainMeter(bars, autoMeter);
  }

  /// La misma canción con otras marcas a mano (sin volver a calcular nada).
  BeatGrid withMarks(List<MeterMark> marks) =>
      BeatGrid._(beats, autoDownbeats, bpm, length, autoMeter, marks);

  final List<double> beats; // segundos
  final double bpm, length;

  /// Tiempos fuertes regularizados, antes de aplicar las marcas a mano.
  final List<double> autoDownbeats;
  final int autoMeter;

  /// Marcas a mano, ordenadas.
  final List<MeterMark> marks;

  /// Tiempos fuertes finales (con las marcas).
  late final List<double> downbeats;

  /// Pulsos por compás del tramo más largo (0 si no se pudo estimar); cada compás de
  /// [bars] lleva los suyos.
  late final int meter;
  late final List<Bar> bars;

  /// Pulso más cercano a [sec] (-1 si no hay pulsos).
  int nearestBeat(double sec) {
    if (beats.isEmpty) return -1;
    final i = beatIndexAt(sec);
    if (i < 0) return 0;
    if (i + 1 < beats.length && beats[i + 1] - sec < sec - beats[i]) {
      return i + 1;
    }
    return i;
  }

  /// Compás a partir de los toques del usuario en cada «1» ([taps] en segundos de la
  /// canción, en orden). Cada toque se lleva al pulso más cercano si está a menos de
  /// medio pulso (el dedo y el altavoz llegan algo tarde); hacen falta 3 toques en pulsos
  /// distintos. Los huecos deben ser el mismo número de pulsos o un múltiplo (un «1» que
  /// se saltó). Null si no cuadran o el compás no está entre 2 y 12.
  MeterMark? markFromTaps(List<double> taps) {
    final idx = <int>[];
    for (final t in taps) {
      final i = nearestBeat(t);
      if (i < 0) continue;
      final p = i + 1 < beats.length
          ? beats[i + 1] - beats[i]
          : (i > 0 ? beats[i] - beats[i - 1] : 0.5);
      if ((beats[i] - t).abs() > p / 2) continue;
      if (idx.isEmpty || i > idx.last) idx.add(i);
    }
    if (idx.length < 3) return null;
    final gaps = [for (var k = 1; k < idx.length; k++) idx[k] - idx[k - 1]];
    final m = gaps.reduce(math.min);
    if (m < 2 || m > 12) return null;
    if (gaps.any((g) => g % m != 0)) return null;
    return MeterMark(beats[idx.first], m);
  }

  /// Las marcas con [mark] añadida: sustituye a las que caen en el tramo que el usuario
  /// acaba de tocar (de la marca a [until], su último toque, con medio segundo de margen),
  /// para que volver a marcar arregle una marca mal puesta.
  List<MeterMark> placeMark(MeterMark mark, double until) => [
    for (final m in marks)
      if (m.at < mark.at - 0.05 || m.at > until + 0.5) m,
    mark,
  ];

  /// Los tiempos fuertes desde cada marca hasta la siguiente (o el final) se cambian por
  /// uno cada `beats` pulsos a partir del pulso de la marca.
  static List<double> _applyMarks(
    List<double> beats,
    List<double> auto,
    List<MeterMark> marks,
  ) {
    if (marks.isEmpty || beats.isEmpty) return auto;
    int near(double t) {
      var best = 0;
      for (var i = 1; i < beats.length; i++) {
        if ((beats[i] - t).abs() < (beats[best] - t).abs()) best = i;
      }
      return best;
    }

    final starts = [for (final m in marks) near(m.at)];
    final out = auto.where((t) => t < beats[starts.first] - 0.02).toList();
    for (var k = 0; k < marks.length; k++) {
      final from = starts[k];
      final to = k + 1 < marks.length ? starts[k + 1] : beats.length;
      for (var i = from; i < to; i += marks[k].beats) {
        out.add(beats[i]);
      }
    }
    return out;
  }

  /// Compás que más compases cubre (entre 2 y 12 pulsos).
  static int _mainMeter(List<Bar> bars, int fallback) {
    final count = <int, int>{};
    for (final b in bars) {
      if (b.beats >= 2 && b.beats <= 12) {
        count[b.beats] = (count[b.beats] ?? 0) + 1;
      }
    }
    if (count.isEmpty) return fallback;
    return count.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }

  /// Pulsos a tempo regular: el modelo a veces pasa a medio tempo (un pulso de cada
  /// dos) o mete dos pulsos casi pegados. El intervalo típico p se mira alrededor de cada
  /// hueco (mediana de los 8 de antes y la de los 8 de después, que deben coincidir: en
  /// un cambio de tempo o en la pausa entre dos canciones no se toca nada). Dos pulsos a
  /// menos de p/2 se funden en uno y un hueco de k·p se rellena con k-1 pulsos.
  ///
  /// Un tramo entero a medio tempo se reconoce porque su pulso es justo el doble que el
  /// del tramo vecino (Jericó: 0,56 s junto a 0,28 s); para p cuenta como la mitad. Un
  /// cambio de tempo de verdad rara vez cae tan justo (en el popurrí de prueba, una balada
  /// de 0,86 s tras un vals de 0,38 s queda a un 13 %).
  static List<double> _steadyTempo(List<double> beats) {
    if (beats.length < 8) return beats;
    List<double> gaps(List<double> b) => [
      for (var i = 1; i < b.length; i++) b[i] - b[i - 1],
    ];
    double median(Iterable<double> x) {
      final w = x.toList()..sort();
      return w[w.length ~/ 2];
    }

    // Intervalo típico alrededor del hueco i (entre b[i] y b[i+1]); null si no está claro.
    double? local(List<double> g, int i) {
      double? med(int from, int to) {
        final a = math.max(from, 0), b = math.min(to, g.length);
        return b - a < 3 ? null : median(g.sublist(a, b));
      }

      final before = med(i - 8, i), after = med(i + 1, i + 9);
      if (before == null) return after;
      if (after == null) return before;
      if ((before - after).abs() > 0.15 * math.max(before, after)) return null;
      return (before + after) / 2;
    }

    // Huecos con los tramos a medio tempo contados como la mitad.
    List<double> halfAware(List<double> g) {
      // Tramos de tempo estable (cada hueco a menos de un 15 % de la mediana de los 4 de antes).
      final runs = <(int, int)>[]; // [desde, hasta) en índices de hueco
      var start = 0;
      for (var i = 1; i <= g.length; i++) {
        if (i < g.length) {
          final m = median(g.sublist(math.max(start, i - 4), i));
          if ((g[i] - m).abs() < 0.15 * m) continue;
        }
        runs.add((start, i));
        start = i;
      }
      final steady = [
        for (final r in runs)
          if (r.$2 - r.$1 >= 3) (r.$1, r.$2, median(g.sublist(r.$1, r.$2))),
      ];
      final eff = [...g];
      for (var r = 0; r < steady.length; r++) {
        final (from, to, p) = steady[r];
        // Vecino más cercano a cada lado con otro tempo.
        double? side(int dir) {
          for (var j = r + dir; j >= 0 && j < steady.length; j += dir) {
            final q = steady[j].$3;
            if ((q - p).abs() > 0.15 * p) return q;
          }
          return null;
        }

        final half = [
          side(-1),
          side(1),
        ].any((q) => q != null && (p / 2 - q).abs() < 0.07 * q);
        if (half) {
          for (var i = from; i < to; i++) {
            eff[i] = g[i] / 2;
          }
        }
      }
      return eff;
    }

    final g0 = halfAware(gaps(beats));
    final merged = <double>[beats.first];
    for (var i = 1; i < beats.length; i++) {
      final p = local(g0, i - 1);
      if (p != null && beats[i] - merged.last < p / 2) {
        merged.last = (merged.last + beats[i]) / 2;
      } else {
        merged.add(beats[i]);
      }
    }
    final eff = halfAware(gaps(merged));
    final out = <double>[merged.first];
    for (var i = 1; i < merged.length; i++) {
      final p = local(eff, i - 1);
      final gap = merged[i] - out.last;
      if (p != null) {
        final k = (gap / p).round();
        if (k >= 2 && (gap / k - p).abs() < 0.15 * p) {
          final last = out.last;
          for (var j = 1; j < k; j++) {
            out.add(last + gap * j / k);
          }
        }
      }
      out.add(merged[i]);
    }
    return out;
  }

  /// Pulso más cercano a cada tiempo fuerte (-1 si ninguno está a menos de 70 ms).
  static List<int> _downIndex(List<double> beats, List<double> downs) {
    final out = <int>[];
    var b = 0;
    for (final d in downs) {
      while (b + 1 < beats.length &&
          (beats[b + 1] - d).abs() <= (beats[b] - d).abs()) {
        b++;
      }
      out.add(beats.isNotEmpty && (beats[b] - d).abs() <= 0.07 ? b : -1);
    }
    return out;
  }

  /// Compás dominante: la distancia en pulsos entre tiempos fuertes que más pulsos cubre
  /// (2 cuenta como 4: suele ser el modelo marcando la mitad del compás).
  static int _meter(List<double> beats, List<double> downs) {
    final idx = _downIndex(beats, downs).where((i) => i >= 0).toList();
    final weight = <int, int>{};
    for (var i = 0; i + 1 < idx.length; i++) {
      var g = idx[i + 1] - idx[i];
      if (g == 2) g = 4;
      if (g >= 3 && g <= 7) weight[g] = (weight[g] ?? 0) + g;
    }
    if (weight.isEmpty) return 0;
    return weight.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }

  /// Tiempos fuertes por tramos de compás fijo, de entre [meters]. Viterbi sobre
  /// (compás, posición en él): avanzar de uno en uno no cuesta; cada desacuerdo con el
  /// modelo cuesta 1 (un fuerte a mitad de un 4/4 solo 0,5: el modelo a veces marca medio
  /// compás); empezar compás antes de tiempo, con el mismo compás o con otro, cuesta
  /// [jump]: solo se recoloca o se cambia de compás si el modelo insiste un buen rato.
  /// Devuelve los tiempos fuertes y el compás que más pulsos cubre.
  static (List<double>, int) _steady(
    List<double> beats,
    List<double> downs,
    Set<int> meters,
  ) {
    if (beats.isEmpty) return (const <double>[], 0);
    const jump = 8.0;
    final isDown = List.filled(beats.length, false);
    for (final i in _downIndex(beats, downs)) {
      if (i >= 0) isDown[i] = true;
    }
    // Estados: (m, p) con p en 0..m-1, puestos en fila.
    final ms = <int>[], ps = <int>[];
    for (final m in meters.toList()..sort()) {
      for (var p = 0; p < m; p++) {
        ms.add(m);
        ps.add(p);
      }
    }
    final n = ms.length;
    double miss(int i, int s) {
      if ((ps[s] == 0) == isDown[i]) return 0;
      return isDown[i] && ms[s] == 4 && ps[s] == 2 ? 0.5 : 1;
    }

    var cost = List<double>.generate(n, (s) => miss(0, s));
    final back = <List<int>>[];
    for (var i = 1; i < beats.length; i++) {
      var best = 0;
      for (var s = 1; s < n; s++) {
        if (cost[s] < cost[best]) best = s;
      }
      final from = List.filled(n, 0);
      final next = List.filled(n, 0.0);
      for (var s = 0; s < n; s++) {
        // El estado anterior natural: misma m, posición anterior (de m-1 a 0 al empezar compás).
        final prev = s - ps[s] + (ps[s] - 1 + ms[s]) % ms[s];
        if (ps[s] == 0 && cost[best] + jump < cost[prev]) {
          from[s] = best;
          next[s] = cost[best] + jump;
        } else {
          from[s] = prev;
          next[s] = cost[prev];
        }
        next[s] += miss(i, s);
      }
      back.add(from);
      cost = next;
    }
    var s = 0;
    for (var q = 1; q < n; q++) {
      if (cost[q] < cost[s]) s = q;
    }
    final state = List.filled(beats.length, 0);
    for (var i = beats.length - 1; i >= 0; i--) {
      state[i] = s;
      if (i > 0) s = back[i - 1][s];
    }
    final cover = <int, int>{};
    for (final st in state) {
      cover[ms[st]] = (cover[ms[st]] ?? 0) + 1;
    }
    final main = cover.entries.reduce((a, b) => b.value > a.value ? b : a).key;
    return (
      [
        for (var i = 0; i < beats.length; i++)
          if (ps[state[i]] == 0) beats[i],
      ],
      main,
    );
  }

  static BeatGrid parse(String json, {List<MeterMark> marks = const []}) {
    final m = jsonDecode(json) as Map<String, Object?>;
    List<double> list(String k) => (m[k] as List? ?? const [])
        .cast<num>()
        .map((n) => n.toDouble())
        .toList();
    return BeatGrid(
      list('beats'),
      list('downbeats'),
      (m['bpm'] as num?)?.toDouble() ?? 0,
      (m['length'] as num?)?.toDouble() ?? 0,
      marks: marks,
    );
  }

  /// Archivo de las marcas a mano, aparte de beats.json (que se puede volver a calcular).
  static File _marksFile(String stemsDir) => File('$stemsDir/meter_marks.json');

  /// Marcas a mano guardadas (vacío si no hay o el archivo está dañado).
  static Future<List<MeterMark>> loadMarks(String stemsDir) async {
    try {
      final m = jsonDecode(await _marksFile(stemsDir).readAsString());
      return [
        for (final e in (m['marks'] as List).cast<Map<String, Object?>>())
          MeterMark((e['t'] as num).toDouble(), (e['beats'] as num).toInt()),
      ];
    } on FileSystemException {
      return const [];
    } on FormatException {
      return const [];
    } on TypeError {
      return const [];
    }
  }

  static Future<void> saveMarks(String stemsDir, List<MeterMark> marks) async {
    final f = _marksFile(stemsDir);
    if (marks.isEmpty) {
      if (f.existsSync()) await f.delete();
      return;
    }
    await f.writeAsString(
      jsonEncode({
        'version': 1,
        'marks': [for (final m in marks) m.toJson()],
      }),
    );
  }

  static List<Bar> _bars(
    List<double> beats,
    List<double> downs,
    double length,
  ) {
    if (downs.isEmpty) return const [];
    final cuts = [
      if (beats.isNotEmpty && beats.first < downs.first - 0.05) beats.first,
      ...downs,
    ];
    final bars = <Bar>[];
    var b = 0;
    for (var i = 0; i < cuts.length; i++) {
      final start = cuts[i];
      // El último compás dura lo que el anterior, sin pasar del final de la canción.
      final double end;
      if (i + 1 < cuts.length) {
        end = cuts[i + 1];
      } else if (bars.isEmpty) {
        end = length;
      } else {
        end = math.min(length, start + (bars.last.end - bars.last.start));
      }
      while (b < beats.length && beats[b] < start - 0.02) {
        b++;
      }
      var n = 0;
      while (b + n < beats.length && beats[b + n] < end - 0.02) {
        n++;
      }
      bars.add(Bar(start, end, n));
    }
    return bars;
  }

  /// Índice del compás que suena en [sec] (-1 antes del primero o después del último).
  int barAt(double sec) {
    if (bars.isEmpty || sec < bars.first.start || sec >= bars.last.end) {
      return -1;
    }
    var lo = 0, hi = bars.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (bars[mid].start <= sec) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// Índice del último pulso que ya sonó en [sec] (-1 antes del primero).
  int beatIndexAt(double sec) {
    var lo = 0, hi = beats.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (beats[mid] <= sec) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo - 1;
  }

  /// Pulso del compás que suena en [sec], contando desde 0 (-1 si no hay).
  int beatInBar(double sec) {
    final i = barAt(sec);
    if (i < 0) return -1;
    var n = -1;
    for (final b in beats) {
      if (b > sec + 0.02) break;
      if (b >= bars[i].start - 0.02) n++;
    }
    return n;
  }

  /// Pulsos de cada compás con el acorde que entra en cada uno. El acorde de un pulso es
  /// el que suena a mitad de él; se escribe en el primer pulso del compás y en cada pulso
  /// donde cambia.
  List<List<BeatSlot>> chordsPerBeat(ChordChart chart) {
    final out = <List<BeatSlot>>[];
    for (final bar in bars) {
      final n = math.max(bar.beats, 1);
      final first = math.max(beatIndexAt(bar.start + 0.02), 0);
      double at(int k) {
        final i = first + k;
        if (i < beats.length && beats[i] < bar.end - 0.02) return beats[i];
        return bar.start + (bar.end - bar.start) * k / n;
      }

      final slots = <BeatSlot>[];
      String? last;
      for (var k = 0; k < n; k++) {
        final t = at(k);
        final next = k + 1 < n ? at(k + 1) : bar.end;
        final ci = chart.indexAt((t + next) / 2);
        final c = ci >= 0 ? chart.chords[ci] : null;
        final show = c != null && (k == 0 || c.label != last);
        slots.add(BeatSlot(t, show ? c : null));
        last = c?.label;
      }
      out.add(slots);
    }
    return out;
  }

  /// Lee `beats.json` o, si no está, lo calcula en otro Isolate con [modelPath].
  /// [progress] va de 0 a 1. Lanza StateError si falta el modelo o falla el cálculo.
  static Future<BeatGrid> load(
    String stemsDir, {
    required String modelPath,
    required int threads,
    ValueNotifier<double>? progress,
  }) async {
    final file = File('$stemsDir/beats.json');
    final marks = await loadMarks(stemsDir);
    try {
      return parse(await file.readAsString(), marks: marks);
    } on FileSystemException {
      // Todavía no se ha analizado.
    } on FormatException {
      // Archivo dañado: se vuelve a calcular.
    }
    if (!File(modelPath).existsSync()) {
      throw StateError(
        tr(
          'Falta el modelo de pulsos ($beatModelFile)',
          'Missing beat model ($beatModelFile)',
        ),
      );
    }
    final prog = calloc<Float>();
    final poll = Timer.periodic(const Duration(milliseconds: 200), (_) {
      progress?.value = prog.value.clamp(0.0, 1.0);
    });
    try {
      final error = await _detect(
        stemsDir,
        modelPath,
        file.path,
        threads,
        prog.address,
      );
      if (error != null) throw StateError(error);
      progress?.value = 1;
      return parse(await file.readAsString(), marks: marks);
    } finally {
      poll.cancel();
      calloc.free(prog);
    }
  }
}

/// En función aparte: el cierre que va al Isolate solo debe ver valores que se puedan enviar.
Future<String?> _detect(
  String stemsDir,
  String modelPath,
  String jsonPath,
  int threads,
  int progressAddr,
) => Isolate.run(() {
  final lib = OpenStemsLib.load();
  const errLen = 512;
  final err = calloc<Uint8>(errLen).cast<Utf8>();
  final dir = stemsDir.toNativeUtf8();
  final model = modelPath.toNativeUtf8();
  final out = jsonPath.toNativeUtf8();
  try {
    final rc = lib.beatsDetect(
      dir,
      model,
      out,
      threads,
      Pointer<Float>.fromAddress(progressAddr),
      err,
      errLen,
    );
    return rc == OsResult.ok ? null : err.toDartString();
  } finally {
    calloc.free(err);
    calloc.free(dir);
    calloc.free(model);
    calloc.free(out);
  }
}, debugName: 'pulsos');
