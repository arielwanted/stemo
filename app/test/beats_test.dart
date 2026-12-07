import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/engine/beats.dart';
import 'package:open_stems/engine/chords.dart';

void main() {
  // 120 BPM en 4/4 con un pulso de anacrusa: pulsos cada 0,5 s desde 0,5; tiempos fuertes en 1, 3, 5.
  final grid = BeatGrid.parse(
    '{"version":1,"length":7.2,"bpm":120.00,'
    '"beats":[0.5,1.0,1.5,2.0,2.5,3.0,3.5,4.0,4.5,5.0,5.5,6.0,6.5],'
    '"downbeats":[1.0,3.0,5.0]}',
  );

  test('lee beats.json y arma los compases', () {
    expect(grid.bpm, 120);
    expect(grid.beats.length, 13);
    expect(
      [for (final b in grid.bars) (b.start, b.end, b.beats)],
      [
        (0.5, 1.0, 1), // anacrusa
        (1.0, 3.0, 4),
        (3.0, 5.0, 4),
        (5.0, 7.0, 4), // el último dura lo que el anterior
      ],
    );
  });

  test('compás y pulso que suenan', () {
    expect(grid.barAt(0.2), -1);
    expect(grid.barAt(0.7), 0);
    expect(grid.barAt(2.99), 1);
    expect(grid.barAt(3.0), 2);
    expect(grid.barAt(7.1), -1);
    expect(grid.beatInBar(1.0), 0);
    expect(grid.beatInBar(1.6), 1);
    expect(grid.beatInBar(4.9), 3);
    expect(grid.beatInBar(0.2), -1);
    expect(grid.beatIndexAt(0.2), -1);
    expect(grid.beatIndexAt(0.5), 0);
    expect(grid.beatIndexAt(1.7), 2);
    expect(grid.beatIndexAt(99), 12);
  });

  test('acordes por pulso', () {
    ChordEvent c(double t, String l) => ChordEvent(t, l, const []);
    final chart = ChordChart([
      c(0, 'N'),
      c(0.9, 'Dm'),
      c(3.2, 'Gm'), // entra en el 1.er pulso del 2.º compás (3,0–3,5)
      c(4.0, 'A'), // entra en el 3.er pulso
    ], 7.2);
    final names = [
      for (final bar in grid.chordsPerBeat(chart))
        [for (final s in bar) s.chord?.label],
    ];
    expect(names, [
      ['N'],
      ['Dm', null, null, null],
      ['Gm', null, 'A', null],
      ['A', null, null, null], // se repite al empezar compás
    ]);
    expect(grid.chordsPerBeat(chart)[2][2].time, 4.0);
  });

  test('el compás no cambia aunque el modelo dude', () {
    // 4/4 a 120 BPM (32 pulsos); el modelo marca uno cada 2 pulsos en medio y se salta uno.
    final beats = [for (var i = 0; i < 32; i++) i * 0.5];
    final downs = [0.0, 2.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 14.0];
    final g = BeatGrid(beats, downs, 120, 16);
    expect(g.meter, 4);
    expect(g.downbeats, [for (var i = 0; i < 8; i++) i * 2.0]);
    expect([for (final b in g.bars) b.beats], List.filled(8, 4));
  });

  test('el tempo no cambia aunque el modelo pase a medio tempo', () {
    // Pulsos cada 0,5 s; de 4 a 8 s solo uno de cada dos, y en 9,0 dos pegados.
    final beats = [
      for (var i = 0; i <= 8; i++) i * 0.5,
      5.0,
      6.0,
      7.0,
      8.0,
      8.5,
      8.96,
      9.04,
      9.5,
      10.0,
      10.5,
      11.0,
      11.5,
    ];
    final g = BeatGrid(beats, [0.0, 2.0, 4.0, 6.0, 8.0, 10.0], 120, 12);
    expect(g.beats.length, 24);
    for (var i = 0; i < 24; i++) {
      expect(g.beats[i], closeTo(i * 0.5, 0.001));
    }
    expect([for (final b in g.bars) b.beats], List.filled(6, 4));
  });

  test('sin tiempos fuertes no hay compases', () {
    final g = BeatGrid.parse('{"beats":[0.5,1.0],"downbeats":[],"length":2}');
    expect(g.bars, isEmpty);
    expect(g.barAt(0.7), -1);
  });
}
