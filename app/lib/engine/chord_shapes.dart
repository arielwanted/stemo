// Cómo tocar un acorde: posiciones de guitarra, ukelele, bajo y piano.
//
// Traído de chordShapes.ts del Himnario (mismo autor) y traducido a Dart:
//   1. Posiciones de libro (abiertas e inversiones) curadas a mano: chord_shapes_data.dart.
//   2. Formas móviles (cejillas) desplazadas a cualquier raíz.
//   3. Motor que busca en el mástil las posiciones que suenan solo notas del acorde.
//   4. Teclado: el acorde se proyecta en dos manos (bajo a la izquierda, acorde a la derecha).
//   5. Bajo: una sola nota (la fundamental o el bajo pedido), una posición por cuerda.
// Las variantes se ordenan por comodidad: la primera es siempre la más práctica.
import '../i18n.dart';

import 'dart:math' as math;

part 'chord_shapes_data.dart';

// ---------------------------------------------------------------------------
// Notas
// ---------------------------------------------------------------------------

const _noteNames = [
  'C',
  'C#',
  'D',
  'D#',
  'E',
  'F',
  'F#',
  'G',
  'G#',
  'A',
  'A#',
  'B',
];

const _notePcs = {
  'C': 0,
  'B#': 0,
  'C#': 1,
  'Db': 1,
  'D': 2,
  'D#': 3,
  'Eb': 3,
  'E': 4,
  'Fb': 4,
  'E#': 5,
  'F': 5,
  'F#': 6,
  'Gb': 6,
  'G': 7,
  'G#': 8,
  'Ab': 8,
  'A': 9,
  'A#': 10,
  'Bb': 10,
  'B': 11,
  'Cb': 11,
};

int _pcOf(int midi) =>
    midi % 12; // % de Dart nunca es negativo con divisor positivo

/// Clase de altura (0 = do) de un nombre de nota, o null.
int? noteToPc(String note) {
  final n = note.trim();
  if (n.isEmpty) return null;
  return _notePcs[n] ?? _notePcs[n[0].toUpperCase() + n.substring(1)];
}

/// «C4», «F#2».
String midiToNoteLabel(int midi) =>
    '${_noteNames[_pcOf(midi)]}${midi ~/ 12 - 1}';

// ---------------------------------------------------------------------------
// Instrumentos
// ---------------------------------------------------------------------------

enum Instrument {
  guitar,
  ukulele,
  bass,
  piano;

  String get label => switch (this) {
    guitar => tr('Guitarra', 'Guitar'),
    ukulele => tr('Ukelele', 'Ukulele'),
    bass => tr('Bajo', 'Bass'),
    piano => tr('Piano', 'Piano'),
  };

  bool get isKeyboard => this == piano;
  FretInstrument get fret => switch (this) {
    guitar => FretInstrument.guitar,
    ukulele => FretInstrument.ukulele,
    bass => FretInstrument.bass,
    piano =>
      FretInstrument.guitar, // el motor de mástil nunca se llama con piano
  };
}

/// Instrumento de cuerdas. Índice 0 = la cuerda que el diagrama pinta a la izquierda
/// (en ukelele reentrante no es la más grave: por eso se guardan alturas MIDI).
class FretInstrument {
  const FretInstrument({
    required this.stringMidi,
    required this.maxFret,
    required this.stringWidth,
    this.maxSpan = 4,
    this.maxFingers = 4,
  });

  final List<int> stringMidi;
  final int maxFret;
  final int maxSpan; // diferencia de trastes de una posición cómoda
  final int maxFingers;
  final double stringWidth; // grosor relativo de las cuerdas en el dibujo

  int get stringCount => stringMidi.length;
  List<int> get stringPcs => [for (final m in stringMidi) _pcOf(m)];
  List<String> get tuning => [for (final m in stringMidi) _noteNames[_pcOf(m)]];
  bool get lowToHigh {
    for (var i = 1; i < stringMidi.length; i++) {
      if (stringMidi[i] <= stringMidi[i - 1]) return false;
    }
    return true;
  }

  static const guitar = FretInstrument(
    stringMidi: [40, 45, 50, 55, 59, 64], // E2 A2 D3 G3 B3 E4
    maxFret: 15,
    stringWidth: 1,
  );
  static const ukulele = FretInstrument(
    stringMidi: [67, 60, 64, 69], // G4 C4 E4 A4 (reentrante)
    maxFret: 12,
    stringWidth: 0.85,
  );
  static const bass = FretInstrument(
    stringMidi: [28, 33, 38, 43], // E1 A1 D2 G2
    maxFret: 17,
    stringWidth: 1.7,
  );
}

/// Teclado: rango visible C2..C6, 5 dedos y hasta una décima por mano.
abstract final class _Piano {
  static const minMidi = 36;
  static const maxMidi = 84;
  static const maxNotesPerHand = 5;
  static const maxHandSpan = 16;
}

// ---------------------------------------------------------------------------
// Cualidades
// ---------------------------------------------------------------------------

/// Semitonos desde la fundamental de cada cualidad (≥ 12 = tensión: 9.ª, 11.ª, 13.ª).
const qualityIntervals = <String, List<int>>{
  'maj': [0, 4, 7],
  'm': [0, 3, 7],
  '7': [0, 4, 7, 10],
  'maj7': [0, 4, 7, 11],
  'm7': [0, 3, 7, 10],
  'mMaj7': [0, 3, 7, 11],
  '6': [0, 4, 7, 9],
  'm6': [0, 3, 7, 9],
  '69': [0, 4, 7, 9, 14],
  'sus2': [0, 2, 7],
  'sus4': [0, 5, 7],
  '7sus4': [0, 5, 7, 10],
  'dim': [0, 3, 6],
  'dim7': [0, 3, 6, 9],
  'm7b5': [0, 3, 6, 10],
  'aug': [0, 4, 8],
  'aug7': [0, 4, 8, 10],
  'add9': [0, 4, 7, 14],
  '9': [0, 4, 7, 10, 14],
  'm9': [0, 3, 7, 10, 14],
  'maj9': [0, 4, 7, 11, 14],
  '11': [0, 4, 7, 10, 14, 17],
  'm11': [0, 3, 7, 10, 14, 17],
  'maj11': [0, 4, 7, 11, 14, 17],
  '13': [0, 4, 7, 10, 14, 21],
  'm13': [0, 3, 7, 10, 14, 21],
  'maj13': [0, 4, 7, 11, 14, 21],
  '7b5': [0, 4, 6, 10],
  '7b9': [0, 4, 7, 10, 13],
  '7#9': [0, 4, 7, 10, 15],
  'maj7#11': [0, 4, 7, 11, 18],
};

Map<String, String> get qualityLabels => {
  'maj': tr('Mayor', 'Major'),
  'm': tr('Menor', 'Minor'),
  '7': tr('Séptima dominante', 'Dominant seventh'),
  'maj7': tr('Mayor séptima', 'Major seventh'),
  'm7': tr('Menor séptima', 'Minor seventh'),
  'mMaj7': tr('Menor con séptima mayor', 'Minor major seventh'),
  '6': tr('Sexta', 'Sixth'),
  'm6': tr('Menor sexta', 'Minor sixth'),
  '69': tr('Sexta novena (6/9)', 'Six-nine (6/9)'),
  'sus2': tr('Suspendida 2.ª', 'Suspended 2nd'),
  'sus4': tr('Suspendida 4.ª', 'Suspended 4th'),
  '7sus4': tr('Séptima suspendida 4.ª', 'Seventh suspended 4th'),
  'dim': tr('Disminuido', 'Diminished'),
  'dim7': tr('Disminuido séptima', 'Diminished seventh'),
  'm7b5': tr('Semidisminuido (m7b5)', 'Half-diminished (m7b5)'),
  'aug': tr('Aumentado', 'Augmented'),
  'aug7': tr('Aumentado séptima', 'Augmented seventh'),
  'add9': tr('Añadida novena', 'Added ninth'),
  '9': tr('Novena dominante', 'Dominant ninth'),
  'm9': tr('Menor novena', 'Minor ninth'),
  'maj9': tr('Mayor novena', 'Major ninth'),
  '11': tr('Oncena dominante', 'Dominant eleventh'),
  'm11': tr('Menor oncena', 'Minor eleventh'),
  'maj11': tr('Mayor oncena', 'Major eleventh'),
  '13': tr('Trecena dominante', 'Dominant thirteenth'),
  'm13': tr('Menor trecena', 'Minor thirteenth'),
  'maj13': tr('Mayor trecena', 'Major thirteenth'),
  '7b5': tr('Séptima con quinta bemol', 'Seventh flat five'),
  '7b9': tr('Séptima con novena bemol', 'Seventh flat nine'),
  '7#9': tr('Séptima con novena sostenida', 'Seventh sharp nine'),
  'maj7#11': tr(
    'Mayor séptima con oncena sostenida',
    'Major seventh sharp eleven',
  ),
};

/// En 11 y 13 se exigen la 7.ª y la tensión (la 3.ª choca con la 11.ª).
const _essentialIntervals = <String, List<int>>{
  '11': [10, 17],
  'm11': [3, 10, 17],
  'maj11': [11, 17],
  '13': [10, 21],
  'm13': [3, 10, 21],
  'maj13': [11, 21],
  'maj7#11': [11, 18],
};

/// Tonos que una posición DEBE tener además de la fundamental (por defecto, todo
/// menos la 5.ª, la omisión habitual).
List<int> requiredToneIntervals(String quality) {
  final iv = qualityIntervals[quality];
  if (iv == null) return const [];
  return _essentialIntervals[quality] ??
      [
        for (final i in iv)
          if (i != 0 && i % 12 != 7) i,
      ];
}

const _qualityAliases = <String, String>{
  '': 'maj',
  'maj': 'maj',
  'm': 'm',
  '7': '7',
  'dom7': '7',
  'maj7': 'maj7',
  'm7': 'm7',
  'mmaj7': 'mMaj7',
  '6': '6',
  'maj6': '6',
  'm6': 'm6',
  '69': '69',
  '6/9': '69',
  '6add9': '69',
  'sus': 'sus4',
  'sus4': 'sus4',
  'sus2': 'sus2',
  '7sus': '7sus4',
  '7sus4': '7sus4',
  'add9': 'add9',
  'add2': 'add9',
  '9': '9',
  'm9': 'm9',
  'maj9': 'maj9',
  '11': '11',
  'm11': 'm11',
  'maj11': 'maj11',
  '13': '13',
  'm13': 'm13',
  'maj13': 'maj13',
  'dim': 'dim',
  'o': 'dim',
  'dim7': 'dim7',
  'o7': 'dim7',
  'm7b5': 'm7b5',
  'm7-5': 'm7b5',
  'min7b5': 'm7b5',
  'm7dim5': 'm7b5',
  'halfdim': 'm7b5',
  'aug': 'aug',
  '+': 'aug',
  '+5': 'aug',
  '#5': 'aug',
  'aug3': 'aug',
  'aug7': 'aug7',
  '7#5': 'aug7',
  '7+5': 'aug7',
  '7+': 'aug7',
  '+7': 'aug7',
  '7b5': '7b5',
  '7-5': '7b5',
  '7b9': '7b9',
  '7-9': '7b9',
  '7#9': '7#9',
  '7+9': '7#9',
  'maj7#11': 'maj7#11',
  'min': 'm',
  'mi': 'm',
  '-': 'm',
  'minor': 'm',
  'major': 'maj',
  'min7': 'm7',
  'mi7': 'm7',
  'min6': 'm6',
  'min9': 'm9',
  'minmaj7': 'mMaj7',
  'mm7': 'mMaj7', // notación latina «AmM7»
  'm/maj7': 'mMaj7',
};

RegExp _ci(String p) => RegExp(p, caseSensitive: false);

/// Sufijo crudo («7M», «ø», «-7», «maj7») → cualidad canónica, o null.
String? normalizeQuality(String rawSuffix) {
  var s = rawSuffix.trim();
  if (s.isEmpty) return 'maj';
  s = s
      .replaceAll('♭', 'b')
      .replaceAll('♯', '#')
      .replaceAll(RegExp('[Δ∆]'), 'maj')
      .replaceAll(RegExp('[øØ]7'), 'm7b5')
      .replaceAll(RegExp('[øØ]'), 'm7b5')
      .replaceAll(RegExp('[°º]7'), 'dim7')
      .replaceAll(RegExp('[°º]'), 'dim');
  s = s.replaceAll(RegExp(r'[\s()\[\]]'), '');
  if (s.isEmpty) return 'maj';
  s = s.replaceAllMapped(RegExp(r'(\d)-(\d)'), (m) => '${m[1]}b${m[2]}');
  if (s.startsWith('-')) s = 'm${s.substring(1)}';
  if (s == '+') {
    s = 'aug';
  } else if (s.endsWith('+')) {
    s = '${s.substring(0, s.length - 1)}#5';
  }
  s = s
      .replaceAll(_ci('MAJ(OR)?'), 'maj')
      .replaceAll(_ci('MIN(OR)?'), 'm')
      .replaceAll(_ci(r'MI$'), 'm')
      .replaceAll(_ci('SUS'), 'sus')
      .replaceAll(_ci('ADD'), 'add')
      .replaceAll(_ci('DIM'), 'dim')
      .replaceAll(_ci('AUG'), 'aug')
      .replaceAll(_ci('DOM'), '')
      .replaceAll(_ci('HALF'), '');
  s = s.replaceFirst(RegExp(r'^M(?=\d|$)'), 'maj'); // M, M7 = mayor
  s = s.replaceFirst(RegExp(r'^7M(?=\d|$)'), 'maj7'); // Bb7M = Bbmaj7
  return _qualityAliases[s.toLowerCase()];
}

class ParsedChord {
  const ParsedChord(
    this.root,
    this.rootPc,
    this.quality,
    this.bass,
    this.bassPc,
  );
  final String root;
  final int rootPc;
  final String quality;
  final String? bass;
  final int? bassPc;
}

/// «F#m7-5», «Bb7M», «A/C#» → raíz + cualidad + bajo. Un sufijo desconocido se
/// recorta hasta la cualidad conocida más cercana, así que toda etiqueta que
/// empiece por una nota tiene diagrama. null si no es un acorde («N», «–»).
ParsedChord? parseChordLabel(String token) {
  var t = token.trim();
  if (t.isEmpty) return null;
  t = t.split(RegExp(r'\s+')).first;
  t = t
      .replaceFirst(RegExp(r'''^[,;:.\-–—|/\\()\[\]<>{}"']+'''), '')
      .replaceFirst(RegExp(r'''[.,;:|\-–—\\()\[\]<>{}"']+$'''), '');
  if (t.isEmpty) return null;

  var main = t;
  String? bass;
  final slash = RegExp(
    r'^(.*)/([A-G][#b]?)$',
    caseSensitive: false,
  ).firstMatch(t);
  if (slash != null) {
    main = slash[1]!;
    bass = slash[2]![0].toUpperCase() + slash[2]!.substring(1);
  }
  final m = RegExp(
    r'^([A-G][#b]?)(.*)$',
    caseSensitive: false,
  ).firstMatch(main);
  if (m == null) return null;
  final root = m[1]![0].toUpperCase() + m[1]!.substring(1);
  final rootPc = noteToPc(root);
  if (rootPc == null) return null;

  final raw = m[2]!;
  var quality = normalizeQuality(raw);
  for (var i = raw.length; i > 0 && quality == null; i--) {
    quality = normalizeQuality(raw.substring(0, i));
  }
  return ParsedChord(
    root,
    rootPc,
    quality ?? 'maj',
    bass,
    bass == null ? null : noteToPc(bass),
  );
}

// ---------------------------------------------------------------------------
// Posiciones
// ---------------------------------------------------------------------------

/// Cejilla: un dedo pisa [fret] de la cuerda [from] a la [to].
class Barre {
  const Barre(this.fret, this.from, this.to);
  final int fret;
  final int from;
  final int to;
}

sealed class Voicing {
  const Voicing(this._label);
  final String _label;
  String get label => spanish ? _label : _labelEn(_label);
}

/// Posición en el mástil: traste por cuerda (-1 apagada, 0 al aire, n absoluto) y
/// dedo por cuerda (0 = ninguno).
class FretVoicing extends Voicing {
  const FretVoicing(
    super._label,
    this.frets,
    this.fingers, {
    this.barres = const [],
  });
  final List<int> frets;
  final List<int> fingers;
  final List<Barre> barres;

  /// Traste más bajo pisado; 0 si usa cuerdas al aire.
  int get position {
    if (frets.contains(0)) return 0;
    final p = frets.where((f) => f > 0);
    return p.isEmpty ? 0 : p.reduce(math.min);
  }

  /// «Abierto», «Cejilla 3.ª», «Traste 5».
  String get positionLabel {
    final p = position;
    if (p == 0) return tr('Abierto', 'Open');
    return barres.any((b) => b.fret == p)
        ? tr('Cejilla $p.ª', 'Barre at fret $p')
        : tr('Traste $p', 'Fret $p');
  }

  /// Ventana de trastes que se dibuja: desde la cejuela si cabe, si no desde el más bajo.
  ({int start, int end}) window([int visible = 4]) {
    final played = frets.where((f) => f > 0).toList();
    final lo = played.isEmpty ? 1 : played.reduce(math.min);
    final hi = played.isEmpty ? 1 : played.reduce(math.max);
    final start = hi <= visible ? 1 : lo;
    return (
      start: start,
      end: start + math.max<int>(visible, hi - start + 1) - 1,
    );
  }

  String describe(Instrument inst) {
    final n = frets.length;
    final parts = [
      for (final (i, f) in frets.indexed)
        f < 0
            ? tr('${n - i}.ª apagada', 'string ${n - i} muted')
            : f == 0
            ? tr('${n - i}.ª al aire', 'string ${n - i} open')
            : tr('${n - i}.ª traste $f', 'string ${n - i} fret $f'),
    ];
    final b = barres.isEmpty
        ? ''
        : tr(
            ', cejilla en traste ${barres.first.fret}',
            ', barre at fret ${barres.first.fret}',
          );
    return '${inst.label}: ${parts.join(', ')}$b';
  }
}

/// Posición de piano: notas MIDI ascendentes, repartidas por manos.
class KeyVoicing extends Voicing {
  const KeyVoicing(
    super._label,
    this.notes, {
    this.leftHand = const [],
    this.rightHand = const [],
  });
  final List<int> notes;
  final List<int> leftHand;
  final List<int> rightHand;

  String describe() =>
      'Piano: ${notes.map(midiToNoteLabel).join(', ')}'
      '${leftHand.isEmpty ? '' : tr('; izquierda ', '; left hand ') + leftHand.map(midiToNoteLabel).join(', ')}';
}

typedef _S = FretVoicing;

enum ShapeSource { open, inversion, movable, generated, keyboard }

class ShapeEntry {
  const ShapeEntry(this.source, this.voicing);
  final ShapeSource source;
  final Voicing voicing;
}

class ChordResolution {
  const ChordResolution({
    required this.chord,
    required this.instrument,
    required this.shapes,
    required this.bassMatched,
    this.monophonic = false,
  });

  final ParsedChord chord;
  final Instrument instrument;

  /// Variantes, la más cómoda primero.
  final List<ShapeEntry> shapes;

  /// false si se pidió un bajo (C/E) y no hay posición que lo tenga.
  final bool bassMatched;

  /// Bajo: una sola nota, no un bloque de acorde.
  final bool monophonic;

  bool get available => shapes.isNotEmpty;
  String get qualityLabel => qualityLabels[chord.quality] ?? chord.quality;
}

// ---------------------------------------------------------------------------
// Geometría
// ---------------------------------------------------------------------------

/// Clases de altura que suenan al tocar [v].
List<int> voicingPitchClasses(Voicing v, Instrument inst) => switch (v) {
  KeyVoicing(:final notes) => [for (final n in notes) _pcOf(n)],
  FretVoicing(:final frets) => [
    for (final (i, f) in frets.indexed)
      if (f >= 0) _pcOf(inst.fret.stringMidi[i] + f),
  ],
};

/// Clase de altura de la nota más grave (compara alturas: el ukelele es reentrante).
int? voicingLowestPc(Voicing v, Instrument inst) {
  switch (v) {
    case KeyVoicing(:final notes):
      return notes.isEmpty ? null : _pcOf(notes.reduce(math.min));
    case FretVoicing(:final frets):
      int? low;
      for (final (i, f) in frets.indexed) {
        if (f < 0) continue;
        final m = inst.fret.stringMidi[i] + f;
        if (low == null || m < low) low = m;
      }
      return low == null ? null : _pcOf(low);
  }
}

/// Desplaza una forma [semis] semitonos, en la octava más baja que quepa.
FretVoicing _transposeShape(FretVoicing s, int semis, FretInstrument inst) {
  final used = s.frets.where((f) => f >= 0);
  if (used.isEmpty) return s;
  final lo = used.reduce(math.min), hi = used.reduce(math.max);
  final cands = [
    for (final k in const [0, 12, -12, 24, -24])
      if (lo + semis + k >= 0 && hi + semis + k <= inst.maxFret) semis + k,
  ];
  if (cands.isEmpty) return s;
  final shift = cands.reduce(math.min);
  final frets = [for (final f in s.frets) f < 0 ? -1 : f + shift];
  // Si la cejilla cae en la cejuela (traste 0), el dedo 1 sobra: los demás bajan uno.
  final toNut = lo + shift == 0;
  final fingers = [
    for (final (i, f) in s.fingers.indexed)
      !toNut || f <= 0
          ? f
          : frets[i] == 0
          ? 0
          : f - 1,
  ];
  return FretVoicing(
    s.label,
    frets,
    fingers,
    barres: [
      for (final b in s.barres)
        if (b.fret + shift > 0) Barre(b.fret + shift, b.from, b.to),
    ],
  );
}

/// Dedos y cejilla coherentes para unos trastes calculados.
FretVoicing _fretting(String label, List<int> frets) {
  final positive = {...frets.where((f) => f > 0)}.toList()..sort();
  final fingerOf = {for (final (i, f) in positive.indexed) f: i + 1};
  final barres = <Barre>[];
  if (positive.isNotEmpty) {
    final lowest = positive.first;
    final strings = [
      for (final (i, f) in frets.indexed)
        if (f == lowest) i,
    ];
    if (strings.length >= 2) {
      final from = strings.first, to = strings.last;
      // Solo es cejilla si ninguna cuerda intermedia queda apagada o más baja.
      if (frets.sublist(from, to + 1).every((f) => f >= lowest)) {
        barres.add(Barre(lowest, from, to));
      }
    }
  }
  return FretVoicing(label, frets, [
    for (final f in frets)
      f < 0
          ? -1
          : f == 0
          ? 0
          : fingerOf[f]!,
  ], barres: barres);
}

// ---------------------------------------------------------------------------
// Motor de mástil: busca posiciones que solo suenen notas del acorde
// ---------------------------------------------------------------------------

List<ShapeEntry> _generateVoicings(
  int rootPc,
  String quality,
  int? bassPc,
  int limit,
  FretInstrument inst,
) {
  final intervals = qualityIntervals[quality];
  if (intervals == null) return const [];
  final chordPcs = {for (final iv in intervals) (rootPc + iv) % 12};
  final required = [
    for (final iv in requiredToneIntervals(quality)) (rootPc + iv) % 12,
  ];
  final stringPcs = inst.stringPcs;
  // El bajo pedido puede no ser del acorde (Am/G): se admite, y debe ser la más grave.
  final allowed = {...chordPcs, ?bassPc};

  final n = inst.stringCount;
  final frets = List.filled(n, -1);
  final seen = <String>{};
  final found = <(List<int>, int)>[];

  void evaluate() {
    final sounded = <int>[];
    final pcs = <int>{};
    var lowMidi = 1 << 30, lowPc = -1;
    for (var i = 0; i < n; i++) {
      final f = frets[i];
      if (f < 0) continue;
      final pc = (stringPcs[i] + f) % 12;
      sounded.add(i);
      pcs.add(pc);
      final midi = inst.stringMidi[i] + f;
      if (midi < lowMidi) {
        lowMidi = midi;
        lowPc = pc;
      }
    }
    if (sounded.length < 3) return; // dos notas no son un acorde
    if (!pcs.contains(rootPc) || !required.every(pcs.contains)) return;
    if (bassPc != null && lowPc != bassPc) return;
    final gaps = sounded.last - sounded.first + 1 - sounded.length;
    if (gaps > 1) return; // sin agujeros internos
    final positive = frets.where((f) => f > 0).toList();
    if (positive.toSet().length > inst.maxFingers) return;
    final key = frets.join(',');
    if (!seen.add(key)) return;

    final lowFret = positive.isEmpty ? 0 : positive.reduce(math.min);
    var score = sounded.length * 12 + pcs.length * 8;
    if (lowPc == rootPc) score += 26; // fundamental en el bajo
    if (bassPc != null) score += 40;
    score -= lowFret * 5;
    if (lowFret > 8) score -= (lowFret - 8) * 14;
    score -= gaps * 14;
    score -= (sounded.length - math.max<int>(3, n - 1)).abs() * 2;
    found.add((List.of(frets), score));
  }

  for (var start = 0; start <= inst.maxFret - 1 - inst.maxSpan; start++) {
    void dfs(int s) {
      if (s == n) {
        evaluate();
        return;
      }
      frets[s] = -1;
      dfs(s + 1);
      for (var f = start; f <= start + inst.maxSpan; f++) {
        if (!allowed.contains((stringPcs[s] + f) % 12)) continue;
        frets[s] = f;
        dfs(s + 1);
      }
      frets[s] = -1;
    }

    dfs(0);
  }

  found.sort((a, b) => b.$2.compareTo(a.$2));
  return [
    for (final (fr, _) in found.take(limit))
      ShapeEntry(
        ShapeSource.generated,
        _fretting(
          fr.contains(0)
              ? tr('Calculado · posición abierta', 'Computed · open position')
              : tr(
                  'Calculado · traste ${fr.where((f) => f > 0).reduce(math.min)}',
                  'Computed · fret ${fr.where((f) => f > 0).reduce(math.min)}',
                ),
          fr,
        ),
      ),
  ];
}

// ---------------------------------------------------------------------------
// Motor de teclado: bajo en la izquierda, acorde cerrado en la derecha
// ---------------------------------------------------------------------------

int? _lowestMidiForPc(int pc, int from, int to) {
  for (var m = math.max(0, from); m <= to; m++) {
    if (_pcOf(m) == pc) return m;
  }
  return null;
}

/// Cuando hay más tonos que dedos se quitan antes la 5.ª y la 11.ª.
int _droppableWeight(int pc, int rootPc) => switch ((pc - rootPc) % 12) {
  7 => 0,
  5 => 1,
  2 || 9 => 2,
  _ => 3,
};

const _lhRootMin = 40; // E2
const _lhRootMax = 51; // D#3
const _lhSecondMax = 59; // B3
const _rhStartMin = 55; // G3
const _rhStartSpan = 12;
const _maxKeyboardNotes = 5;
const _maxKeyboardSpan = 21;

/// Menor = mejor: castiga racimos de segundas, premia aperturas medias y la
/// fundamental arriba.
num _voicingScore(List<int> notes, int rootPc) {
  if (notes.isEmpty) return double.infinity;
  final span = notes.last - notes.first;
  var clusters = 0;
  for (var i = 1; i < notes.length; i++) {
    if (notes[i] - notes[i - 1] <= 2) clusters++;
  }
  return span +
      clusters * 6 +
      (_pcOf(notes.last) == rootPc ? 0 : 2) +
      (notes.any((m) => _pcOf(m) == rootPc) ? 0 : 1) +
      (span < 5 ? 4 : 0);
}

List<int>? _bestAscendingVoicing(List<int> pcs, int rootPc, int maxSpan) {
  if (pcs.isEmpty) return null;
  final ordered = [...pcs]
    ..sort((a, b) => ((a - rootPc) % 12).compareTo((b - rootPc) % 12));
  List<int>? best;
  num bestScore = double.infinity;
  for (var r = 0; r < ordered.length; r++) {
    final seq = [...ordered.sublist(r), ...ordered.sublist(0, r)];
    final first = _lowestMidiForPc(
      seq[0],
      _rhStartMin,
      _rhStartMin + _rhStartSpan,
    );
    if (first == null) continue;
    final notes = [first];
    var ok = true;
    for (var i = 1; i < seq.length; i++) {
      final next = _lowestMidiForPc(seq[i], notes.last + 1, _Piano.maxMidi);
      if (next == null) {
        ok = false;
        break;
      }
      notes.add(next);
    }
    if (!ok || notes.last - notes.first > maxSpan) continue;
    final score = _voicingScore(notes, rootPc);
    if (best == null ||
        score < bestScore ||
        (score == bestScore && notes.last < best.last)) {
      best = notes;
      bestScore = score;
    }
  }
  return best;
}

List<int>? _dropWorstTone(
  List<int> pcs,
  int rootPc,
  List<int> protectedPcs, {
  bool allowRoot = false,
}) {
  var victim = -1;
  var weight = 1 << 30;
  for (final (i, pc) in pcs.indexed) {
    if (protectedPcs.contains(pc) || (!allowRoot && pc == rootPc)) continue;
    final w = pc == rootPc ? 4 : _droppableWeight(pc, rootPc);
    if (w < weight) {
      weight = w;
      victim = i;
    }
  }
  if (victim < 0) return null;
  return [...pcs]..removeAt(victim);
}

List<int>? _rightHand(
  int rootPc,
  String quality,
  List<int> required,
  List<int> excluded,
  int minimumNotes,
) {
  final intervals = qualityIntervals[quality]!;
  final all = {for (final iv in intervals) (rootPc + iv) % 12}.toList();
  var working = [
    for (final pc in all)
      if (!excluded.contains(pc)) pc,
  ];
  final protectedPcs = [
    for (final pc in required)
      if (!excluded.contains(pc)) pc,
  ];
  // La 3.ª define mayor/menor: no se sacrifica.
  final third = intervals.where((iv) => iv == 3 || iv == 4).firstOrNull;
  if (third != null && !excluded.contains((rootPc + third) % 12)) {
    protectedPcs.add((rootPc + third) % 12);
  }
  final allowRoot = all.length > 4; // en 9/11/13 la fundamental ya está abajo
  final minNotes = math.min(minimumNotes, working.length);

  while (working.length > _Piano.maxNotesPerHand) {
    final next = _dropWorstTone(
      working,
      rootPc,
      protectedPcs,
      allowRoot: allowRoot,
    );
    if (next == null) break;
    working = next;
  }
  List<int>? best;
  num bestScore = double.infinity;
  for (var attempt = 0; attempt < 10; attempt++) {
    final c = _bestAscendingVoicing(working, rootPc, _Piano.maxHandSpan);
    if (c != null) {
      final sc = _voicingScore(c, rootPc);
      if (sc < bestScore) {
        bestScore = sc;
        best = c;
      }
    }
    if (working.length <= minNotes) break;
    final next = _dropWorstTone(
      working,
      rootPc,
      protectedPcs,
      allowRoot: allowRoot,
    );
    if (next == null) break;
    working = next;
  }
  return best;
}

List<int>? _leftHand(int rootPc, String quality, int? bassPc, bool open) {
  final startPc = bassPc ?? rootPc;
  final low = _lowestMidiForPc(startPc, _lhRootMin, _lhRootMax);
  if (low == null) return null;
  if (!open) return [low];
  final fifthIv = qualityIntervals[quality]!
      .where((iv) => iv == 6 || iv == 7 || iv == 8)
      .firstOrNull;
  final fifthPc = fifthIv == null ? null : (rootPc + fifthIv) % 12;
  // Segunda nota: la 5.ª; si el bajo ya es la 5.ª (C/G), la fundamental.
  final secondPc = fifthPc != null && fifthPc != startPc
      ? fifthPc
      : rootPc != startPc
      ? rootPc
      : null;
  var second = secondPc == null
      ? null
      : _lowestMidiForPc(secondPc, low + 1, _lhSecondMax);
  if (second != null && second - low > _Piano.maxHandSpan) second = null;
  return second == null ? [low] : [low, second];
}

/// Respaldo de una sola pila: no debería hacer falta, pero ningún acorde se queda sin dibujo.
KeyVoicing? _keyboardStack(int rootPc, String quality, int? bassPc) {
  final intervals = qualityIntervals[quality]!;
  final required = [
    for (final iv in requiredToneIntervals(quality)) (rootPc + iv) % 12,
  ];
  final base = {
    for (final iv in intervals)
      if (iv < 12) (rootPc + iv) % 12,
  }.toList();
  final tension = {
    for (final iv in intervals)
      if (iv >= 12) (rootPc + iv) % 12,
  }.toList();
  final startPc = bassPc ?? rootPc;
  final start = _lowestMidiForPc(startPc, _Piano.minMidi + 12, _Piano.maxMidi);
  if (start == null) return null;
  int dist(int pc) => ((pc - rootPc) % 12 - (startPc - rootPc) % 12) % 12;
  base.sort((a, b) => dist(a).compareTo(dist(b)));
  tension.sort((a, b) => dist(a).compareTo(dist(b)));
  var playable = [...base, ...tension];
  final keep = [...required, startPc];
  while (playable.length > _maxKeyboardNotes) {
    var victim = -1, weight = 1 << 30;
    for (final (i, pc) in playable.indexed) {
      if (keep.contains(pc) || pc == rootPc) continue;
      final w = _droppableWeight(pc, rootPc);
      if (w < weight) {
        weight = w;
        victim = i;
      }
    }
    if (victim < 0) break;
    playable = [...playable]..removeAt(victim);
  }
  final notes = [start];
  for (final pc in playable) {
    if (pc == startPc) continue;
    final next = _lowestMidiForPc(pc, notes.last + 1, _Piano.maxMidi);
    if (next != null) notes.add(next);
  }
  if (notes.last - notes.first > _maxKeyboardSpan) return null;
  final sounding = {for (final m in notes) _pcOf(m)};
  if (!sounding.contains(rootPc) || !required.every(sounding.contains)) {
    return null;
  }
  return KeyVoicing(tr('Posición fundamental', 'Root position'), notes);
}

List<ShapeEntry> _keyboardVoicings(
  int rootPc,
  String quality,
  int? bassPc,
  int limit,
) {
  if (qualityIntervals[quality] == null) return const [];
  final required = [
    for (final iv in requiredToneIntervals(quality)) (rootPc + iv) % 12,
  ];
  final out = <ShapeEntry>[];
  final seen = <String>{};
  for (final (open, label) in [
    (false, tr('Bajo + acorde', 'Bass + chord')),
    (true, tr('Abierta', 'Open')),
  ]) {
    if (out.length >= math.min(2, math.max(1, limit))) break;
    final left = _leftHand(rootPc, quality, bassPc, open);
    if (left == null) continue;
    // La derecha no repite lo de la izquierda, salvo la fundamental.
    final excluded = {
      for (final m in left)
        if (_pcOf(m) != rootPc) _pcOf(m),
    }.toList();
    final right = _rightHand(rootPc, quality, required, excluded, open ? 2 : 3);
    if (right == null || right.isEmpty) continue;
    if (left.reduce(math.max) >= right.reduce(math.min)) continue;
    final notes = {...left, ...right}.toList()..sort();
    if (notes.length < 3) continue;
    final sounding = {for (final m in notes) _pcOf(m)};
    if (!sounding.contains(rootPc) || !required.every(sounding.contains)) {
      continue;
    }
    if (bassPc != null && _pcOf(notes.first) != bassPc) continue;
    if (!seen.add('${left.join(',')}|${right.join(',')}')) continue;
    out.add(
      ShapeEntry(
        ShapeSource.keyboard,
        KeyVoicing(label, notes, leftHand: left, rightHand: right),
      ),
    );
  }
  if (out.isEmpty) {
    final stack = _keyboardStack(rootPc, quality, bassPc);
    if (stack != null) out.add(ShapeEntry(ShapeSource.keyboard, stack));
  }
  return out;
}

// ---------------------------------------------------------------------------
// Bajo: una sola nota
// ---------------------------------------------------------------------------

List<ShapeEntry> _bassNotes(int pc, FretInstrument inst) => [
  for (var s = 0; s < inst.stringCount; s++)
    if ((pc - inst.stringPcs[s]) % 12 case final f when f <= inst.maxFret)
      ShapeEntry(
        ShapeSource.generated,
        FretVoicing(
          f == 0
              ? tr(
                  'Cuerda ${inst.stringCount - s} al aire',
                  'String ${inst.stringCount - s} open',
                )
              : tr(
                  'Cuerda ${inst.stringCount - s} · traste $f',
                  'String ${inst.stringCount - s} · fret $f',
                ),
          [for (var i = 0; i < inst.stringCount; i++) i == s ? f : -1],
          [
            for (var i = 0; i < inst.stringCount; i++)
              i == s ? (f > 0 ? 1 : 0) : -1,
          ],
        ),
      ),
];

// ---------------------------------------------------------------------------
// Orden por comodidad y resolución
// ---------------------------------------------------------------------------

/// Mayor = más cómoda: de libro, cuerdas al aire, zona baja del mástil, CAGED,
/// poco estiramiento y sonido lleno.
int _comfort(ShapeEntry e, FretInstrument inst) {
  final v = e.voicing;
  if (v is! FretVoicing) return 0;
  final frets = v.frets;
  final played = frets.where((f) => f > 0).toList();
  final sounding = frets.where((f) => f >= 0).length;
  final open = frets.where((f) => f == 0).length;
  final pos = played.isEmpty ? 0 : played.reduce(math.min);
  final span = played.isEmpty ? 0 : played.reduce(math.max) - pos;

  var score = switch (e.source) {
    ShapeSource.open || ShapeSource.inversion => 60,
    ShapeSource.movable => 45,
    _ => 0,
  };
  score += open * 22;
  score += pos == 0
      ? 34
      : pos <= 3
      ? 30
      : pos <= 5
      ? 24
      : pos <= 8
      ? 12
      : pos <= 10
      ? -16
      : -40 - (pos - 10) * 8;
  if (inst.lowToHigh) {
    // Raíz (y cejilla) en la 6.ª o 5.ª cuerda: formas CAGED.
    final lowest = frets.indexWhere((f) => f >= 0);
    if (lowest == 0) score += 16;
    if (lowest == 1) score += 12;
    if (v.barres.isNotEmpty && (lowest == 0 || lowest == 1)) score += 10;
  }
  score -= span * (span >= 4 ? 12 : 6);
  score -= math.max(0, played.length - 4) * 8;
  score -= math.max(0, inst.stringCount - sounding - 1) * 4;
  return score;
}

final _cache = <String, ChordResolution>{};

/// Posiciones de [label] en [instrument], la más cómoda primero; null si no es un
/// acorde. Se guarda en caché: resolver el mismo acorde dos veces no repite trabajo.
ChordResolution? resolveChord(
  String label,
  Instrument instrument, {
  int maxVariants = 3,
}) {
  final p = parseChordLabel(label);
  if (p == null) return null;
  final key =
      '$spanish|${instrument.name}|${p.rootPc}:${p.quality}:${p.bassPc ?? ''}|$maxVariants';
  return _cache[key] ??= _resolve(p, instrument, maxVariants);
}

ChordResolution _resolve(ParsedChord p, Instrument instrument, int max) {
  if (instrument.isKeyboard) {
    final shapes = _keyboardVoicings(p.rootPc, p.quality, p.bassPc, max);
    return ChordResolution(
      chord: p,
      instrument: instrument,
      shapes: shapes,
      bassMatched:
          p.bassPc == null ||
          (shapes.isNotEmpty &&
              shapes.every(
                (e) => voicingLowestPc(e.voicing, instrument) == p.bassPc,
              )),
    );
  }
  final inst = instrument.fret;
  if (instrument == Instrument.bass) {
    return ChordResolution(
      chord: p,
      instrument: instrument,
      // La más cómoda primero: cuerda al aire o traste más bajo.
      shapes:
          (_bassNotes(p.bassPc ?? p.rootPc, inst)..sort(
                (a, b) => (a.voicing as FretVoicing).frets
                    .reduce(math.max)
                    .compareTo(
                      (b.voicing as FretVoicing).frets.reduce(math.max),
                    ),
              ))
              .take(max)
              .toList(),
      bassMatched: true,
      monophonic: true,
    );
  }

  final root = _noteNames[p.rootPc];
  final (open, inversions, movable) = switch (instrument) {
    Instrument.guitar => (_guitarOpen, _guitarInversions, _guitarMovable),
    _ => (
      _ukuleleOpen,
      const <String, List<_S>>{},
      const <String, List<(String, _S)>>{},
    ),
  };
  final staticInv = p.bassPc == null
      ? null
      : inversions['$root:${p.quality}:${_noteNames[p.bassPc!]}'];
  final staticOpen = open['$root:${p.quality}'];

  var entries = <ShapeEntry>[];
  if (staticInv != null) {
    entries = [for (final s in staticInv) ShapeEntry(ShapeSource.inversion, s)];
  } else if (staticOpen != null) {
    entries = [for (final s in staticOpen) ShapeEntry(ShapeSource.open, s)];
  } else {
    entries = [
      for (final (canon, s) in movable[p.quality] ?? const <(String, _S)>[])
        ShapeEntry(
          ShapeSource.movable,
          _transposeShape(s, (p.rootPc - noteToPc(canon)!) % 12, inst),
        ),
    ];
  }

  var bassMatched = true;
  if (p.bassPc != null && staticInv == null) {
    final matching = [
      for (final e in entries)
        if (voicingLowestPc(e.voicing, instrument) == p.bassPc) e,
    ];
    if (matching.isNotEmpty) {
      entries = matching;
    } else {
      final gen = _generateVoicings(p.rootPc, p.quality, p.bassPc, 2, inst);
      if (gen.isNotEmpty) {
        entries = gen;
      } else {
        bassMatched = false;
      }
    }
  }
  if (entries.isEmpty) {
    entries = _generateVoicings(p.rootPc, p.quality, p.bassPc, max, inst);
  }
  if (entries.isEmpty) {
    // Bajo imposible en esa afinación: el acorde sin ese bajo (y bassMatched=false).
    entries = _generateVoicings(p.rootPc, p.quality, null, max, inst);
  }
  if (entries.length < max) {
    final seen = {
      for (final e in entries) (e.voicing as FretVoicing).frets.join(','),
    };
    for (final c in _generateVoicings(
      p.rootPc,
      p.quality,
      p.bassPc,
      max * 2,
      inst,
    )) {
      if (!seen.add((c.voicing as FretVoicing).frets.join(','))) continue;
      entries.add(c);
      if (entries.length >= max) break;
    }
  }
  // Orden estable: comodidad, luego posición más baja, luego fuente.
  final indexed = [...entries.indexed];
  indexed.sort((a, b) {
    final ca = _comfort(a.$2, inst), cb = _comfort(b.$2, inst);
    if (ca != cb) return cb.compareTo(ca);
    final pa = (a.$2.voicing as FretVoicing).position;
    final pb = (b.$2.voicing as FretVoicing).position;
    if (pa != pb) return pa.compareTo(pb);
    final sa = a.$2.source.index, sb = b.$2.source.index;
    return sa != sb ? sa.compareTo(sb) : a.$1.compareTo(b.$1);
  });
  return ChordResolution(
    chord: p,
    instrument: instrument,
    shapes: [for (final (_, e) in indexed.take(max)) e],
    bassMatched: bassMatched,
  );
}

String _labelEn(String es) => es
    .replaceFirst('Abierto', 'Open')
    .replaceFirst('Cejilla completa', 'Full barre')
    .replaceFirst('Cejilla (raíz', 'Barre (root')
    .replaceFirst('Cejilla (sin 3ª)', 'Barre (no 3rd)')
    .replaceFirst('Cejilla', 'Barre')
    .replaceFirst('Raíz en', 'Root on')
    .replaceAll('1ª', '1st')
    .replaceAll('2ª', '2nd')
    .replaceAll('3ª', '3rd')
    .replaceAll('4ª', '4th')
    .replaceAll('5ª', '5th')
    .replaceAll('6ª', '6th');
