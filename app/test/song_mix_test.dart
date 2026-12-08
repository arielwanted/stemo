import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/engine/song_mix.dart';
import 'package:open_stems/engine/stem_player.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('mix'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('la mezcla guardada vuelve igual', () {
    SongMix()
      ..volume[Stem.drums] = 0.5
      ..left[Stem.vocals] = 0
      ..right[Stem.bass] = 1.5
      ..muted.add(Stem.other)
      ..solo.add(Stem.bass)
      ..tempoPct = 90
      ..pitch = -2
      ..save(dir.path);
    final m = SongMix.load(dir.path);
    expect(m.volume, {Stem.drums: 0.5});
    expect(m.left, {Stem.vocals: 0.0});
    expect(m.right, {Stem.bass: 1.5});
    expect(m.muted, {Stem.other});
    expect(m.solo, {Stem.bass});
    expect((m.tempoPct, m.pitch), (90, -2));
  });

  test('sin archivo o roto: mezcla original', () {
    expect(SongMix.load(dir.path).volume, isEmpty);
    File('${dir.path}/mix.json').writeAsStringSync('{"volume": 3');
    final m = SongMix.load(dir.path);
    expect((m.volume.length, m.tempoPct, m.pitch), (0, 100, 0));
  });
}
