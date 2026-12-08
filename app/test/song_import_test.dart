import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/engine/song_import.dart';
import 'package:open_stems/engine/stem_player.dart';

void main() {
  test('carpeta con los nombres del motor', () {
    final songs = songsInFolder('Mi canción', [
      'drums.wav',
      'bass.wav',
      'other.wav',
      'vocals.WAV',
      'chords.json',
    ]);
    expect(songs.keys, ['Mi canción']);
    expect(songs['Mi canción']![Stem.vocals], 'vocals.WAV');
  });

  test('pistas exportadas, dos canciones en la misma carpeta', () {
    final songs = songsInFolder('Descargas', [
      for (final s in ['Batería', 'Bajo', 'Otros', 'Voz', 'Piano'])
        'Uno - Dos - $s.wav',
      for (final s in ['Drums', 'Bass', 'Other', 'Vocals']) 'Three - $s.wav',
      'Uno - Dos - mezcla.wav',
    ]);
    expect(songs.keys, ['Uno - Dos', 'Three']);
    expect(songs['Uno - Dos']![Stem.piano], 'Uno - Dos - Piano.wav');
  });

  test('si falta una pista no es una canción', () {
    expect(
      songsInFolder('x', ['drums.wav', 'bass.wav', 'vocals.wav']),
      isEmpty,
    );
  });
}
