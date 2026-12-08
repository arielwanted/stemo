import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/engine/export.dart';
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

  test('secuencia: orden natural y sin el número que solo ordena', () {
    final t = tracksInFolder([
      '10 Keys.mp3',
      '2 Bass.wav',
      '1 Click.mp3',
      'a.txt',
    ]);
    expect(t.map((e) => e.label), ['Click', 'Bass', 'Keys']);
    expect(t.first.file, '1 Click.mp3');
  });

  test('secuencia exportada: fuera el título repetido, aunque lleve guion', () {
    final t = tracksInFolder([
      'Linda - 83bpm - Bass.wav',
      'Linda - 83bpm - Click.wav',
      'Linda - 83bpm - Gtr - L.wav',
    ]);
    expect(t.map((e) => e.label), ['Bass', 'Click', 'Gtr - L']);
  });

  test('clic y guía se reconocen; instrumentos no', () {
    for (final cue in ['Click 83 bpm', 'Guia', 'GUÍA', 'Cues', 'metro_1']) {
      expect(Stem.track(0, cue).isCue, isTrue, reason: cue);
    }
    for (final other in ['Guitar', 'Gtr Steel', 'Clicks Perc', 'Bass']) {
      expect(Stem.track(0, other).isCue, isFalse, reason: other);
    }
  });

  test('writeWav16 intercala los canales y recorta', () {
    final dir = Directory.systemTemp.createTempSync('stemo');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/a.wav';
    writeWav16(path, Float32List.fromList([0.5, 2, -0.5, -2]));
    final bytes = File(path).readAsBytesSync();
    expect(bytes.length, 44 + 8);
    expect(String.fromCharCodes(bytes, 0, 4), 'RIFF');
    expect(ByteData.sublistView(bytes).getUint32(40, Endian.little), 8);
    expect(Int16List.sublistView(bytes, 44), [16384, -16384, 32767, -32768]);
  });

  test('exportar y reabrir una secuencia conserva orden y nombres', () {
    final labels = ['Click', 'Guia', 'Bass', '2 Gtr'];
    final t = tracksInFolder([
      for (var i = 0; i < labels.length; i++)
        Export.stemFileName('Linda - 83bpm', Stem.track(i, labels[i])),
    ]);
    expect(t.map((e) => e.label), labels);
    expect(Export.stemFileName('x', Stem.bass), startsWith('x - '));
    expect(Export.stemFileName('x', Stem.bass), isNot(contains('02')));
  });
}
