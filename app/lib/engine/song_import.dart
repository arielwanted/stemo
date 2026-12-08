import 'stem_player.dart';

/// Reconoce las pistas de una carpeta ya separada: tanto `vocals.wav` como las que exporta la
/// app (`<título> - Voz.wav`, en español o en inglés).
const _names = {
  'drums': Stem.drums,
  'batería': Stem.drums,
  'bateria': Stem.drums,
  'bass': Stem.bass,
  'bajo': Stem.bass,
  'other': Stem.other,
  'otros': Stem.other,
  'vocals': Stem.vocals,
  'voz': Stem.vocals,
  'guitar': Stem.guitar,
  'guitarra': Stem.guitar,
  'piano': Stem.piano,
};

/// Análisis y ajustes que la app guarda junto a las pistas; si vienen, se conservan.
const songDataFiles = {
  'chords.json',
  'beats.json',
  'lyrics.json',
  'lyrics.heard.json',
  'meter_marks.json',
  'mix.json',
};

/// Canciones completas (4 pistas como mínimo) entre [files], por título y con el nombre de
/// archivo de cada pista. Los archivos sin título van con [folder].
Map<String, Map<Stem, String>> songsInFolder(
  String folder,
  Iterable<String> files,
) {
  final found = <String, Map<Stem, String>>{};
  for (final file in files) {
    if (!file.toLowerCase().endsWith('.wav')) continue;
    final base = file.substring(0, file.length - 4);
    final cut = base.lastIndexOf(' - ');
    final stem = _names[base.substring(cut < 0 ? 0 : cut + 3).toLowerCase()];
    if (stem == null) continue;
    final title = cut < 0 ? folder : base.substring(0, cut);
    (found[title] ??= {})[stem] = file;
  }
  found.removeWhere(
    (_, s) =>
        ![Stem.drums, Stem.bass, Stem.other, Stem.vocals].every(s.containsKey),
  );
  return found;
}
