import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/engine/chord_shapes.dart';

const _roots = [
  'C',
  'C#',
  'D',
  'Eb',
  'E',
  'F',
  'F#',
  'G',
  'Ab',
  'A',
  'Bb',
  'B',
];

/// Clases de altura que deben y pueden sonar en [label].
({Set<int> allowed, Set<int> required, int root, int? bass}) _theory(
  String label,
) {
  final p = parseChordLabel(label)!;
  final iv = qualityIntervals[p.quality]!;
  return (
    allowed: {for (final i in iv) (p.rootPc + i) % 12, ?p.bassPc},
    required: {
      p.rootPc,
      for (final i in requiredToneIntervals(p.quality)) (p.rootPc + i) % 12,
    },
    root: p.rootPc,
    bass: p.bassPc,
  );
}

void _checkFret(String label, Instrument inst, ChordResolution r) {
  final t = _theory(label);
  final fi = inst.fret;
  expect(r.available, isTrue, reason: '$label en ${inst.label}: sin posición');
  for (final e in r.shapes) {
    final v = e.voicing as FretVoicing;
    final what = '$label ${inst.label} ${v.frets} (${e.source.name})';
    expect(v.frets.length, fi.stringCount, reason: what);
    expect(v.fingers.length, fi.stringCount, reason: what);
    final pcs = voicingPitchClasses(v, inst).toSet();
    expect(t.allowed.containsAll(pcs), isTrue, reason: '$what: nota ajena');
    final played = v.frets.where((f) => f > 0).toList();
    if (played.isNotEmpty) {
      expect(
        played.reduce(math.max) - played.reduce(math.min),
        lessThanOrEqualTo(fi.maxSpan + 1),
        reason: '$what: no llega la mano',
      );
    }
    expect(v.frets.every((f) => f <= fi.maxFret), isTrue, reason: what);
    for (final b in v.barres) {
      for (var s = b.from; s <= b.to; s++) {
        expect(
          v.frets[s],
          greaterThanOrEqualTo(b.fret),
          reason: '$what: cejilla',
        );
      }
    }
    if (r.monophonic) {
      expect(v.frets.where((f) => f >= 0).length, 1, reason: what);
      expect(pcs, {t.bass ?? t.root}, reason: what);
    } else {
      expect(
        pcs.containsAll(t.required),
        isTrue,
        reason: '$what: falta un tono',
      );
      expect(pcs.length, greaterThanOrEqualTo(2), reason: what);
      if (t.bass != null && r.bassMatched) {
        expect(voicingLowestPc(v, inst), t.bass, reason: '$what: bajo');
      }
    }
  }
}

void _checkKeys(String label, ChordResolution r) {
  final t = _theory(label);
  expect(r.available, isTrue, reason: '$label en piano: sin posición');
  for (final e in r.shapes) {
    final v = e.voicing as KeyVoicing;
    final what = '$label piano ${v.notes.map(midiToNoteLabel)}';
    expect(v.notes.length, greaterThanOrEqualTo(3), reason: what);
    expect(v.notes, orderedEquals([...v.notes]..sort()), reason: what);
    expect(v.notes.toSet().length, v.notes.length, reason: what);
    expect(v.notes.every((m) => m >= 36 && m <= 84), isTrue, reason: what);
    final pcs = {for (final m in v.notes) m % 12};
    expect(t.allowed.containsAll(pcs), isTrue, reason: '$what: nota ajena');
    expect(pcs.containsAll(t.required), isTrue, reason: '$what: falta un tono');
    if (t.bass != null) expect(v.notes.first % 12, t.bass, reason: what);
    if (v.leftHand.isNotEmpty) {
      expect(
        v.leftHand.reduce(math.max) < v.rightHand.reduce(math.min),
        isTrue,
        reason: '$what: manos cruzadas',
      );
      expect(v.rightHand.length, lessThanOrEqualTo(5), reason: what);
      expect(
        v.rightHand.last - v.rightHand.first,
        lessThanOrEqualTo(16),
        reason: what,
      );
    }
  }
}

void main() {
  test('lee las etiquetas de Chordino y de cifrado latino', () {
    String q(String l) => parseChordLabel(l)!.quality;
    expect(q('C'), 'maj');
    expect(q('Am7'), 'm7');
    expect(q('Bbmaj7'), 'maj7');
    expect(q('Bb7M'), 'maj7');
    expect(q('F#m7-5'), 'm7b5');
    expect(q('Eø'), 'm7b5');
    expect(q('Ddim'), 'dim');
    expect(q('Aaug'), 'aug');
    expect(q('G+'), 'aug');
    expect(q('C6/9'), '69');
    expect(q('AmM7'), 'mMaj7');
    expect(q('C7alt'), '7'); // sufijo raro → la cualidad conocida más cercana
    final s = parseChordLabel('A/C#')!;
    expect((s.rootPc, s.quality, s.bassPc), (9, 'maj', 1));
    expect(parseChordLabel('N'), isNull);
    expect(parseChordLabel(''), isNull);
  });

  test('las posiciones de libro suenan su acorde', () {
    final g = resolveChord('C', Instrument.guitar)!;
    expect((g.shapes.first.voicing as FretVoicing).frets, [-1, 3, 2, 0, 1, 0]);
    expect(g.shapes.first.source, ShapeSource.open);
    final inv = resolveChord('D/F#', Instrument.guitar)!;
    expect((inv.shapes.first.voicing as FretVoicing).frets, [2, 0, 0, 2, 3, 2]);
    final uk = resolveChord('Am', Instrument.ukulele)!;
    expect((uk.shapes.first.voicing as FretVoicing).frets, [2, 0, 0, 0]);
  });

  test('una cejilla que cae en la cejuela pierde el dedo 1', () {
    // E9 sale de la forma móvil de F9 bajada un traste: 0 2 0 1 0 2.
    final r = resolveChord('E9', Instrument.guitar, maxVariants: 6)!;
    final mov = r.shapes.where((e) => e.source == ShapeSource.movable);
    expect(mov, isNotEmpty);
    final v = mov.first.voicing as FretVoicing;
    expect(v.frets, [0, 2, 0, 1, 0, 2]);
    expect(v.fingers, [0, 2, 0, 1, 0, 3]);
    expect(v.barres, isEmpty);
  });

  test('el bajo da una sola nota y el piano reparte en dos manos', () {
    final b = resolveChord('C/E', Instrument.bass)!;
    expect(b.monophonic, isTrue);
    // Re: primero la cuerda de Re al aire, no el traste 10 de la cuerda de Mi.
    final d = resolveChord('Dm', Instrument.bass)!;
    expect(
      [for (final e in d.shapes) (e.voicing as FretVoicing).frets],
      [
        [-1, -1, 0, -1],
        [-1, 5, -1, -1],
        [-1, -1, -1, 7],
      ],
    );
    expect((b.shapes.first.voicing as FretVoicing).frets, [0, -1, -1, -1]);
    final p = resolveChord('C', Instrument.piano)!;
    final k = p.shapes.first.voicing as KeyVoicing;
    expect(k.label, 'Bajo + acorde');
    expect(k.leftHand.map(midiToNoteLabel), ['C3']);
    expect(k.notes.map((m) => m % 12).toSet(), {0, 4, 7});
  });

  test('todas las raíces y cualidades tienen posición válida', () {
    for (final root in _roots) {
      for (final quality in qualityIntervals.keys) {
        final label = '$root${quality == 'maj' ? '' : quality}';
        for (final inst in Instrument.values) {
          final r = resolveChord(label, inst)!;
          expect(r.chord.quality, quality, reason: label);
          if (inst.isKeyboard) {
            _checkKeys(label, r);
          } else {
            _checkFret(label, inst, r);
          }
        }
      }
    }
  });

  test('inversiones: el bajo pedido es la nota más grave', () {
    for (final root in _roots) {
      for (final q in const ['', 'm', '7']) {
        final p = parseChordLabel('$root$q')!;
        final third = (p.rootPc + (q == 'm' ? 3 : 4)) % 12;
        final fifth = (p.rootPc + 7) % 12;
        for (final b in [third, fifth]) {
          final label =
              '$root$q/${const ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'][b]}';
          for (final inst in Instrument.values) {
            final r = resolveChord(label, inst)!;
            if (inst.isKeyboard) {
              _checkKeys(label, r);
            } else {
              _checkFret(label, inst, r);
            }
            if (inst == Instrument.guitar || inst.isKeyboard) {
              expect(r.bassMatched, isTrue, reason: '$label ${inst.label}');
            }
          }
        }
      }
    }
  });
}
