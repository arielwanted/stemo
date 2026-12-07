import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/main.dart';

void main() {
  test('un nombre vacío o solo de puntos no sale de stems/', () {
    for (final base in ['', '.', '..', '...', ' .. ']) {
      expect(songFolderName(base), 'cancion', reason: '«$base»');
    }
    expect(songFolderName('a/b: c?'), 'a_b_ c_');
    expect(songFolderName('...Baby One More Time'), '...Baby One More Time');
  });

  test('solo se borra una carpeta hija directa de stems/', () {
    for (final path in [
      '/f',
      '/f/stems',
      '/f/stems/',
      '/f/stems/..',
      '/f/stems/.',
      '/f/stems/a/..',
      '/f/models/x',
    ]) {
      expect(isSongFolder(path, '/f'), isFalse, reason: path);
    }
    expect(isSongFolder('/f/stems/Mi canción', '/f'), isTrue);
  });
}
