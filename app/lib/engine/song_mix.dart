import 'dart:convert';
import 'dart:io';

import 'stem_player.dart';

/// Cómo dejó el usuario una canción; se guarda en mix.json junto a sus pistas.
class SongMix {
  final volume = <Stem, double>{}, left = <Stem, double>{};
  final right = <Stem, double>{};
  final muted = <Stem>{}, solo = <Stem>{};
  int tempoPct = 100, pitch = 0;

  static File _file(String stemsDir) => File('$stemsDir/mix.json');

  /// Sin archivo, o si no se entiende, la mezcla original.
  static SongMix load(String stemsDir, [List<Stem> stems = Stem.values]) {
    final mix = SongMix();
    try {
      final j = jsonDecode(_file(stemsDir).readAsStringSync()) as Map;
      void levels(String key, Map<Stem, double> into) {
        for (final s in stems) {
          final v = (j[key] as Map?)?[s.name] as num?;
          if (v != null) into[s] = v.toDouble().clamp(0, 2);
        }
      }

      void flags(String key, Set<Stem> into) {
        final names = j[key] as List? ?? const [];
        into.addAll(stems.where((s) => names.contains(s.name)));
      }

      levels('volume', mix.volume);
      levels('left', mix.left);
      levels('right', mix.right);
      flags('muted', mix.muted);
      flags('solo', mix.solo);
      mix.tempoPct = (j['tempo'] as num? ?? 100).round().clamp(
        (StemPlayer.minTempo * 100).round(),
        (StemPlayer.maxTempo * 100).round(),
      );
      mix.pitch = (j['pitch'] as num? ?? 0).round().clamp(
        -StemPlayer.maxPitch,
        StemPlayer.maxPitch,
      );
    } on Object {
      return SongMix();
    }
    return mix;
  }

  void save(String stemsDir) {
    Map<String, double> levels(Map<Stem, double> m) => {
      for (final e in m.entries) e.key.name: e.value,
    };
    try {
      _file(stemsDir).writeAsStringSync(
        jsonEncode({
          'volume': levels(volume),
          'left': levels(left),
          'right': levels(right),
          'muted': [for (final s in muted) s.name],
          'solo': [for (final s in solo) s.name],
          'tempo': tempoPct,
          'pitch': pitch,
        }),
      );
    } on FileSystemException {
      // La canción se borró o no queda sitio: no hay nada que recordar.
    }
  }
}
