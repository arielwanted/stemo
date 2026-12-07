import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/engine/chords.dart';

void main() {
  test('lee chords.json y encuentra el acorde que suena', () {
    final c = ChordChart.parse(
      '{"version":1,"length":12.0,"chords":['
      '{"t":0.0,"label":"N","notes":[]},'
      '{"t":0.5,"label":"C","notes":[48,64,67]},'
      '{"t":4.0,"label":"G/B","notes":[47,62,67]}]}',
    );
    expect(c.length, 12.0);
    expect(c.chords.length, 3);
    expect(c.indexAt(0.2), 0);
    expect(c.indexAt(3.9), 1);
    expect(c.indexAt(100), 2);
    expect(c.chords[2].notes, [47, 62, 67]);
    expect(c.isEmpty, isFalse);
  });

  test('reduce nombres al vocabulario elegido', () {
    expect(simplifyChord('Am7b5', ChordLevel.triads), 'Am');
    expect(simplifyChord('C6/E', ChordLevel.triads), 'C');
    expect(simplifyChord('Ddim', ChordLevel.triads), 'Dm');
    expect(simplifyChord('Aaug', ChordLevel.triads), 'A');
    expect(simplifyChord('Bbmaj7', ChordLevel.triads), 'Bb');
    expect(simplifyChord('Bbmaj7', ChordLevel.sevenths), 'Bbmaj7');
    expect(simplifyChord('F#m7', ChordLevel.sevenths), 'F#m7');
    expect(simplifyChord('C7/G', ChordLevel.sevenths), 'C7');
    expect(simplifyChord('Ebm6', ChordLevel.sevenths), 'Ebm');
    expect(simplifyChord('G/B', ChordLevel.all), 'G/B');
    expect(simplifyChord('N', ChordLevel.triads), 'N');
  });

  test('funde los acordes cortos con sus vecinos', () {
    ChordChart chart(List<(double, String)> cs, double len) =>
        ChordChart([for (final (t, l) in cs) ChordEvent(t, l, const [])], len);
    List<(double, String)> flat(ChordChart c) => [
      for (final e in c.chords) (e.time, e.label),
    ];

    // Dm · Ddim de paso · Dm → un solo Dm; C7 y C se unen al quitar la 7.ª.
    final a = chart([
      (0, 'Dm'),
      (3, 'Ddim'),
      (3.4, 'Dm'),
      (6, 'C7'),
      (8, 'C'),
      (10, 'F'),
    ], 14);
    expect(flat(a.simplified(ChordLevel.triads)), [
      (0.0, 'Dm'),
      (6.0, 'C'),
      (10.0, 'F'),
    ]);
    expect(flat(a.simplified(ChordLevel.sevenths)), [
      (0.0, 'Dm'),
      (6.0, 'C7'),
      (8.0, 'C'),
      (10.0, 'F'),
    ]);
    expect(identical(a.simplified(ChordLevel.all), a), isTrue);

    // El corto va al vecino más largo: aquí el siguiente, que empieza antes.
    final b = chart([(0, 'G'), (2, 'Abm'), (2.5, 'A'), (8, 'D')], 12);
    expect(flat(b.simplified(ChordLevel.triads)), [
      (0.0, 'G'),
      (2.0, 'A'),
      (8.0, 'D'),
    ]);

    // Silencio corto al principio y uno fuera de la canción al final.
    final c = chart([(0.19, 'N'), (0.23, 'C'), (4, 'G'), (32.2, 'N')], 32);
    expect(flat(c.simplified(ChordLevel.triads)), [(0.19, 'C'), (4.0, 'G')]);
  });

  test('deduce el tono y quita los acordes sueltos fuera de él', () {
    ChordChart chart(List<(double, String)> cs, double len) =>
        ChordChart([for (final (t, l) in cs) ChordEvent(t, l, const [])], len);
    List<String> names(ChordChart c) => [for (final e in c.chords) e.label];

    // Re menor: Ebm de 2 s fuera → se funde; E de 4 s (largo) y A (sensible) se quedan.
    final a = chart([
      (0, 'Dm'),
      (8, 'Ebm'),
      (10, 'Gm'),
      (16, 'A7'),
      (20, 'E'),
      (24, 'Dm'),
      (32, 'F'),
      (40, 'Dm'),
    ], 48);
    final s = a.simplified(ChordLevel.triads);
    expect(s.key, const MusicKey(2, true));
    expect(s.key!.label, 'Dm');
    expect(names(s), ['Dm', 'Gm', 'A', 'E', 'Dm', 'F', 'Dm']);

    // Un Bbm que vuelve muchas veces (préstamo de verdad): en Sencillos se queda en
    // el tono (Bb); con séptimas se respeta.
    final b = chart([
      for (var i = 0; i < 6; i++) ...[
        (i * 8.0, 'F'),
        (i * 8.0 + 4, 'Bb'),
        (i * 8.0 + 6, 'Bbm'),
      ],
    ], 48);
    final t = b.simplified(ChordLevel.triads);
    expect(t.key, const MusicKey(5, false));
    expect(names(t), isNot(contains('Bbm')));
    final t7 = b.simplified(ChordLevel.sevenths);
    expect(names(t7).where((n) => n == 'Bbm').length, 6);

    // Con outSec 0 no se filtra nada por tono.
    expect(names(a.simplified(ChordLevel.triads, outSec: 0)), contains('Ebm'));
  });

  test('transporta raíz y bajo', () {
    expect(transposeChord('C', 2), 'D');
    expect(transposeChord('Am7', -2), 'Gm7');
    expect(transposeChord('G/B', 1), 'Ab/C');
    expect(transposeChord('Bbm', 2), 'Cm');
    expect(transposeChord('N', 3), 'N');
    expect(transposeChord('F#dim', -12), 'F#dim');
  });
}
