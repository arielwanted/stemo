import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/engine/beats.dart';

import 'popurri_beats_test.dart' show fMeasure;

// Jericó entero: la cuadrícula que el usuario aprobó en el Xiaomi (2026-11-25) queda congelada
// en jerico_grid_golden.json. Rehacerla (solo si se aprueba una nueva):
//   UPDATE_GOLDEN=1 flutter test test/jerico_beats_test.dart
void main() {
  test('Jericó: la cuadrícula aprobada no cambia', () {
    final g = BeatGrid.parse(
      File('test/fixtures/jerico_beats.json').readAsStringSync(),
    );
    final golden = File('test/fixtures/jerico_grid_golden.json');
    if (Platform.environment['UPDATE_GOLDEN'] == '1') {
      golden.writeAsStringSync(
        jsonEncode({
          'meter': g.meter,
          'beats': g.beats,
          'downbeats': g.downbeats,
        }),
      );
    }
    final m = jsonDecode(golden.readAsStringSync()) as Map<String, Object?>;
    List<double> l(String k) =>
        (m[k] as List).cast<num>().map((n) => n.toDouble()).toList();
    expect(g.meter, m['meter']);
    expect(fMeasure(g.beats, l('beats'), tol: 0.02), greaterThan(0.99));
    expect(fMeasure(g.downbeats, l('downbeats'), tol: 0.02), greaterThan(0.99));
  });
}
