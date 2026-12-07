import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/engine/beats.dart';

// Pista sintética de popurrí (models/export/make_tempo_test.py): 4/4 a 120 → 3/4 a 90 →
// pausa → 4/4 a 140 → 3/4 a 160 → 4/4 a 70. popurri_beats.json = lo que da Beat This! en
// escritorio; popurri_truth.json = la respuesta exacta.

/// Aciertos (a menos de [tol] s) entre [found] y [truth]: F = 2·P·R / (P + R).
double fMeasure(List<double> found, List<double> truth, {double tol = 0.07}) {
  if (found.isEmpty || truth.isEmpty) return 0;
  var hits = 0, j = 0;
  for (final t in truth) {
    while (j < found.length && found[j] < t - tol) {
      j++;
    }
    if (j < found.length && (found[j] - t).abs() <= tol) {
      hits++;
      j++;
    }
  }
  final p = hits / found.length, r = hits / truth.length;
  return p + r == 0 ? 0 : 2 * p * r / (p + r);
}

List<double> _list(Map<String, Object?> m, String k) =>
    (m[k] as List).cast<num>().map((n) => n.toDouble()).toList();

void main() {
  final rawJson = File('test/fixtures/popurri_beats.json').readAsStringSync();
  final raw = jsonDecode(rawJson) as Map<String, Object?>;
  final truth = jsonDecode(
    File('test/fixtures/popurri_truth.json').readAsStringSync(),
  ) as Map<String, Object?>;
  final tBeats = _list(truth, 'beats'), tDowns = _list(truth, 'downbeats');
  final sections = (truth['sections'] as List).cast<Map<String, Object?>>();

  test('popurrí sintético: medida', () {
    final g = BeatGrid.parse(rawJson);
    // ignore: avoid_print
    print(
      'modelo: pulsos F=${fMeasure(_list(raw, 'beats'), tBeats).toStringAsFixed(3)} '
      'fuertes F=${fMeasure(_list(raw, 'downbeats'), tDowns).toStringAsFixed(3)}\n'
      'app:    pulsos F=${fMeasure(g.beats, tBeats).toStringAsFixed(3)} '
      'fuertes F=${fMeasure(g.downbeats, tDowns).toStringAsFixed(3)} '
      'compás=${g.meter} bpm=${g.bpm}',
    );
    for (final s in sections) {
      final a = (s['start'] as num).toDouble(),
          b = (s['end'] as num).toDouble();
      List<double> inS(List<double> x) =>
          x.where((t) => t >= a - 0.05 && t < b - 0.05).toList();
      final bars = g.bars.where(
        (x) => x.start >= a - 0.05 && x.start < b - 0.05,
      );
      final counts = <int, int>{};
      for (final x in bars) {
        counts[x.beats] = (counts[x.beats] ?? 0) + 1;
      }
      // ignore: avoid_print
      print(
        '  ${s['bpm']} ${s['meter']}/4: modelo F=${fMeasure(inS(_list(raw, 'beats')), inS(tBeats)).toStringAsFixed(2)}'
        '/${fMeasure(inS(_list(raw, 'downbeats')), inS(tDowns)).toStringAsFixed(2)}'
        '  app F=${fMeasure(inS(g.beats), inS(tBeats)).toStringAsFixed(2)}'
        '/${fMeasure(inS(g.downbeats), inS(tDowns)).toStringAsFixed(2)}  compases(pulsos:n)=$counts',
      );
    }
  });

  test('popurrí sintético: la app no estropea lo que el modelo acierta', () {
    final g = BeatGrid.parse(rawJson);
    for (final s in sections) {
      final a = (s['start'] as num).toDouble();
      final b = (s['end'] as num).toDouble();
      // Vals a 160: el propio modelo se desvía del pulso (huecos de 0,38–0,46 s con
      // 0,375 de verdad); ahí solo salva la corrección a mano.
      if (s['bpm'] == 160) continue;
      List<double> inS(List<double> x) =>
          x.where((t) => t >= a - 0.05 && t < b - 0.05).toList();
      for (final k in ['beats', 'downbeats']) {
        final truthK = k == 'beats' ? tBeats : tDowns;
        final app = k == 'beats' ? g.beats : g.downbeats;
        expect(
          fMeasure(inS(app), inS(truthK)),
          greaterThanOrEqualTo(
            fMeasure(inS(_list(raw, k)), inS(truthK)) - 0.02,
          ),
          reason: '${s['bpm']} BPM ${s['meter']}/4, $k',
        );
      }
    }
    // El vals a 90 sale en 3 (salvo los primeros compases, donde el modelo sigue en 4).
    final waltz = g.bars.where((x) => x.start >= 24.4 && x.start < 48.4);
    expect(waltz.where((x) => x.beats == 3).length, greaterThanOrEqualTo(9));
    // La balada a 70 no se dobla a 140.
    final ballad = g.beats.where((t) => t >= 91.9 && t < 119.3).length;
    expect(ballad, 32);
    // En la pausa entre canciones (48,5–50,0 s) la app no añade pulsos. (El modelo ya pone
    // 2, sigue el pulso en el silencio; quitarlos pide mirar el volumen de las pistas.)
    bool inPause(double t) => t > 48.6 && t < 49.9;
    expect(
      g.beats.where(inPause).length,
      lessThanOrEqualTo(_list(raw, 'beats').where(inPause).length),
    );
  });

  test(
    'popurrí sintético: «Marca el 1» pone el compás que el modelo no ve',
    () {
      // Como en Money (7/4): pulsos bien, tiempos fuertes cada 4 en toda la canción. Así
      // los vals (3/4) salen mal hasta que el usuario marca el 1. (El vals a 160 del modelo
      // no vale aquí: ya falla en los pulsos, 42 de 48, y contar de 3 en 3 se desfasa.)
      // Hasta 92 s: con los pulsos exactos, la balada a 70 cae justo al doble del tramo
      // 140/160 (que _steadyTempo junta en uno de 0,43 s) y se tomaría por medio tempo.
      final beats = tBeats.where((t) => t < 92).toList();
      final downs = tDowns.where((t) => t < 92).toList();
      final g = BeatGrid(
        beats,
        [for (var i = 0; i < beats.length; i += 4) beats[i]],
        120,
        92,
      );
      // El usuario toca en los tres primeros «1» de cada tramo, algo tarde (+80 ms).
      MeterMark? tap(double a) => g.markFromTaps(
        downs.where((t) => t >= a - 0.05).take(3).map((t) => t + 0.08).toList(),
      );
      final marks = [tap(74)!, tap(24.5)!, tap(50)!]; // en cualquier orden
      expect([for (final m in marks) m.beats], [3, 3, 4]);
      final h = g.withMarks(marks);
      final before = fMeasure(g.downbeats, downs);
      final after = fMeasure(h.downbeats, downs);
      // ignore: avoid_print
      print('fuertes F sin marcas $before → con marcas $after');
      expect(after, greaterThan(0.99));
      for (final s in sections.where((s) => (s['end'] as num) <= 92)) {
        final a = (s['start'] as num).toDouble();
        final b = (s['end'] as num).toDouble();
        final bars = h.bars.where(
          (x) => x.start >= a - 0.05 && x.end <= b + 0.05,
        );
        expect(
          bars.every((x) => x.beats == s['meter']),
          isTrue,
          reason: '${s['bpm']} BPM ${s['meter']}/4',
        );
      }
      // Antes de la primera marca no cambia nada.
      expect(
        h.downbeats.where((t) => t < 24.4).toList(),
        g.downbeats.where((t) => t < 24.4).toList(),
      );
      // Toques que no cuadran (5 y luego 7 pulsos) no dan compás.
      final bb = g.beats;
      final i0 = g.nearestBeat(60);
      expect(g.markFromTaps([bb[i0], bb[i0 + 5], bb[i0 + 12]]), isNull);
      // Un «1» que se salta cuenta: huecos de 3 y 6 → 3. Dos toques no bastan.
      expect(g.markFromTaps([bb[i0], bb[i0 + 3], bb[i0 + 9]])?.beats, 3);
      expect(g.markFromTaps([bb[i0], bb[i0 + 3]]), isNull);
      // Volver a marcar arregla una marca mal puesta: un 3 con el 1 corrido un pulso en
      // 76 s; el usuario vuelve a tocar desde el 1 de las 74 y la marca vieja desaparece.
      final wrong = MeterMark(bb[g.nearestBeat(76.25) + 1], 3);
      final w = g.withMarks([marks[1], marks[2], wrong]);
      final retap = downs
          .where((t) => t >= 73.95)
          .take(4)
          .map((t) => t + 0.08)
          .toList();
      final fixed = w.withMarks(
        w.placeMark(w.markFromTaps(retap)!, retap.last),
      );
      expect(fixed.marks.length, 3);
      expect(fMeasure(fixed.downbeats, downs), greaterThan(0.99));
      // Sin marcas, igual que antes.
      expect(g.withMarks(const []).downbeats, g.downbeats);
    },
  );
}
