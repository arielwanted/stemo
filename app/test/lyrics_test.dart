// Letra: lectura de lyrics.json, partición en líneas y acordes sobre las palabras.
// Palabras inventadas (nunca letras reales con derechos en el repo).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_stems/engine/chords.dart';
import 'package:open_stems/engine/lyrics.dart';

List<LyricWord> words(List<(double, String)> w) => [
  for (final (t, s) in w) LyricWord(t, s),
];

ChordChart chart(List<(double, String)> c) =>
    ChordChart([for (final (t, l) in c) ChordEvent(t, l, const [])], 60);

void main() {
  group('splitSegment', () {
    test('parte en una mayúscula tras una pausa', () {
      final l = Lyrics.splitSegment(
        words([
          (1, 'uno'),
          (1.4, 'dos'),
          (2, 'tres'),
          (3.2, 'Cuatro'),
          (3.5, 'cinco'),
        ]),
        4.5,
      );
      expect(l.map((x) => x.text), ['uno dos tres', 'Cuatro cinco']);
      expect(l[0].end, 3.2); // acaba donde empieza la siguiente
      expect(l[1].end, 4.5);
    });

    test('una mayúscula sin pausa (nombre propio) no parte', () {
      final l = Lyrics.splitSegment(
        words([(1, 'gloria'), (1.3, 'a'), (1.6, 'Dios'), (2, 'siempre')]),
        3,
      );
      expect(l.length, 1);
    });

    test('una pausa larga parte aunque no haya mayúscula', () {
      final l = Lyrics.splitSegment(
        words([(1, 'uno'), (1.4, 'dos'), (4, 'tres')]),
        5,
      );
      expect(l.map((x) => x.text), ['uno dos', 'tres']);
    });

    test('mayúsculas con tilde y Ñ cuentan', () {
      final l = Lyrics.splitSegment(
        words([(1, 'uno'), (2, 'Él'), (3, 'dos'), (4, 'Ñandú')]),
        5,
      );
      expect(l.map((x) => x.text), ['uno', 'Él dos', 'Ñandú']);
    });

    test('una línea demasiado larga se corta por su mayor pausa', () {
      final w = [
        for (var i = 0; i < 16; i++) (i * 0.3 + (i >= 9 ? 0.5 : 0), 'p$i'),
      ];
      final l = Lyrics.splitSegment(words(w), 10);
      expect(l.length, 2);
      expect(l[0].words.length, 9);
      expect(l.every((x) => x.words.length <= 12), isTrue);
    });
  });

  test('parse lee el json del motor y descarta segmentos vacíos', () {
    const js =
        '{"version":1,"language":"es","length":30.0,"lines":['
        '{"t":2.0,"end":5.0,"text":"a b","words":[[2.0,"a"],[2.5,"b"]]},'
        '{"t":6.0,"end":7.0,"text":"","words":[]},'
        '{"t":8.0,"end":9.5,"text":"c","words":[[8.0,"c"]]}]}';
    final ly = Lyrics.parse(js);
    expect(ly.language, 'es');
    expect(ly.length, 30);
    expect(ly.lines.map((l) => l.text), ['a b', 'c']);
    expect(ly.lines[1].end, 9.5);
  });

  test('lineAt da la última línea que ya empezó', () {
    final ly = Lyrics([
      LyricLine(words([(2, 'a')]), 4),
      LyricLine(words([(5, 'b')]), 7),
    ]);
    expect(ly.lineAt(0), -1);
    expect(ly.lineAt(2), 0);
    expect(ly.lineAt(4.5), 0); // entre líneas sigue resaltada la anterior
    expect(ly.lineAt(6), 1);
    expect(ly.lineAt(100), 1);
  });

  group('placeChords', () {
    final ly = Lyrics([
      LyricLine(words([(2, 'a'), (3, 'b'), (4, 'c')]), 5),
      LyricLine(words([(5, 'd'), (6, 'e')]), 7),
    ]);

    test('cada acorde sobre la palabra que suena al entrar', () {
      final p = ly.placeChords(chart([(0, 'C'), (3.5, 'G'), (5.5, 'Am')]));
      expect(p[0].map((x) => (x.word, x.chord.label)), [(0, 'C'), (1, 'G')]);
      // G sigue sonando al empezar la segunda línea: no se repite.
      expect(p[1].map((x) => (x.word, x.chord.label)), [(0, 'Am')]);
    });

    test(
      'sin acorde (N) no se pinta y dos en la misma palabra dejan el último',
      () {
        final p = ly.placeChords(
          chart([(0, 'N'), (2.1, 'C'), (2.5, 'F'), (4.2, 'N')]),
        );
        expect(p[0].map((x) => (x.word, x.chord.label)), [(0, 'F')]);
        expect(p[1], isEmpty);
      },
    );

    test('un acorde que vuelve tras otro se vuelve a pintar', () {
      final p = ly.placeChords(chart([(0, 'C'), (3, 'G'), (5, 'C')]));
      expect(p[1].map((x) => x.chord.label), ['C']);
    });
  });

  group('letra a mano', () {
    final heard = Lyrics([
      LyricLine(
        words([
          (1, 'sol'),
          (1.5, 'de'),
          (2, 'marmol'),
          (3, 'luna'),
          (3.5, 'gris'),
        ]),
        4,
      ),
      LyricLine(words([(6, 'viene'), (6.5, 'el'), (7, 'tren')]), 8),
    ], length: 10);

    test('cada palabra escrita toma el tiempo de la oída, con los versos del usuario', () {
      final l = Lyrics.align(
        heard,
        'Sol de mármol,\n\nluna gris viene\nel tren',
      );
      expect(l.manual, isTrue);
      expect(l.lines.map((x) => x.text), [
        'Sol de mármol,',
        'luna gris viene',
        'el tren',
      ]);
      expect(l.lines[0].words.map((w) => w.time), [1, 1.5, 2]);
      expect(l.lines[1].start, 3);
      expect(l.lines[0].end, 3); // acaba donde empieza la siguiente
      expect(l.lines[2].end, 8); // la última, donde acababa lo oído
    });

    test('una palabra mal oída se cambia en su sitio', () {
      final l = Lyrics.align(heard, 'sol de mármara luna gris\nviene el tren');
      expect(l.lines[0].words[2].time, 2);
    });

    test(
      'las palabras de más se reparten entre sus vecinas y no van hacia atrás',
      () {
        final l = Lyrics.align(
          heard,
          'oh sol de mármol luna gris\nya viene el tren hoy',
        );
        final t = [for (final w in l.words) w.time];
        expect(t.first, closeTo(0.65, 1e-9)); // antes de «sol», un paso
        expect(t[6], closeTo(4.75, 1e-9)); // «ya», entre «gris» y «viene»
        expect(t.last, closeTo(7.35, 1e-9)); // tras «tren», un paso
        for (var i = 1; i < t.length; i++) {
          expect(t[i], greaterThanOrEqualTo(t[i - 1]));
        }
      },
    );

    test(
      'se guarda y se vuelve a leer igual, sin volver a partir las líneas',
      () {
        final l = Lyrics.align(heard, 'Sol de mármol Luna gris viene el tren');
        final back = Lyrics.parse(l.toJson());
        expect(back.manual, isTrue);
        expect(back.lines.length, 1);
        expect(back.lines[0].words.length, 8);
        expect(back.lines[0].end, l.lines[0].end);
      },
    );

    test('corregir guarda lo oído aparte, alinea siempre contra ello y se puede volver', () async {
      final dir = await Directory.systemTemp.createTemp('lyrics');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}/lyrics.json').writeAsString(heard.toJson());
      await Lyrics.saveManual(dir.path, 'nada que ver');
      final l = await Lyrics.saveManual(dir.path, 'sol de marmol\nluna gris');
      expect(
        l.lines[1].start,
        3,
      ); // contra lo oído, no contra la corrección anterior
      expect((await Lyrics.cached(dir.path))!.manual, isTrue);
      final back = await Lyrics.restoreHeard(dir.path);
      expect(back!.manual, isFalse);
      expect(back.words.length, 8);
      expect(await Lyrics.restoreHeard(dir.path), isNull);
    });
  });
}
