import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/engine/chords.dart';

// chords.json de «El Gran Desfile de Jericó» entero (206 s, re menor), tal como lo da
// el motor en escritorio (HTDemucs fp16w + Chordino).
void main() {
  final raw = ChordChart.parse(
    File('test/fixtures/jerico_chords.json').readAsStringSync(),
  );

  test('Sencillos en Jericó: todo dentro de re menor', () {
    final s = raw.simplified(ChordLevel.triads);
    expect(s.key, const MusicKey(2, true));
    final names = {for (final c in s.chords) c.label};
    // Bbm (préstamo) → Bb; B de paso (0,6 s) fundido; D se queda (dominante de Gm).
    expect(names, {'Dm', 'C', 'F', 'Gm', 'Bb', 'A', 'Am', 'D'});
  });

  test('Con 7.ª respeta el préstamo Bbm', () {
    final s = raw.simplified(ChordLevel.sevenths);
    expect(s.chords.map((c) => c.label), contains(startsWith('Bbm')));
  });
}
