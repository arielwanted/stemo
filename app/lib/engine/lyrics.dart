// Letra de una canción: lyrics.json junto a las pistas (lo escribe os_lyrics_transcribe,
// whisper.cpp sobre la voz separada), partida en líneas para mostrar y con los acordes encima.
import '../i18n.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';

import 'chords.dart';
import 'openstems_ffi.dart';

/// Archivo del modelo de voz en `filesDir/models/` (Whisper small, cuantizado q5_1).
const lyricsModelFile = 'ggml-small-q5_1.bin';

/// Una palabra y el segundo en que empieza a cantarse.
class LyricWord {
  const LyricWord(this.time, this.text);
  final double time;
  final String text;
}

/// Una línea para mostrar: sus palabras y cuándo empieza y acaba.
class LyricLine {
  const LyricLine(this.words, this.end);
  final List<LyricWord> words;
  final double end;
  double get start => words.first.time;
  String get text => words.map((w) => w.text).join(' ');
}

/// Un acorde colocado sobre una palabra de una línea.
class PlacedChord {
  const PlacedChord(this.word, this.chord);
  final int word; // índice de la palabra en la línea
  final ChordEvent chord;
}

/// Pausa a partir de la cual una mayúscula empieza otra línea, y pausa que corta siempre.
const _breakWithCapital = 0.8, _breakAlways = 2.0;

/// Más palabras que esto en una línea no caben bien en un móvil: se corta en la mayor pausa.
const _maxWords = 12;

/// Segundos por palabra al repartir las que quedan fuera de lo oído (al principio o al final).
const _wordStep = 0.35;

class Lyrics {
  Lyrics(
    this.lines, {
    this.language = '',
    this.length = 0,
    this.manual = false,
  });

  final List<LyricLine> lines;
  final String language;
  final double length;

  /// Corregida o pegada a mano (cada línea es un verso del usuario: no se vuelve a partir).
  final bool manual;

  bool get isEmpty => lines.isEmpty;

  /// Lee el json del motor. Whisper suele juntar dos versos en un segmento («…arrogante De
  /// piedra…»): se parte donde hay una pausa y la palabra siguiente va en mayúscula.
  static Lyrics parse(String json) {
    final m = jsonDecode(json) as Map<String, dynamic>;
    final manual = m['manual'] == true;
    final out = <LyricLine>[];
    for (final seg in (m['lines'] as List? ?? const [])) {
      final s = seg as Map<String, dynamic>;
      final words = [
        for (final w in (s['words'] as List? ?? const []))
          LyricWord((w[0] as num).toDouble(), w[1] as String),
      ];
      if (words.isEmpty) continue;
      final end = (s['end'] as num).toDouble();
      if (manual) {
        out.add(LyricLine(words, end));
      } else {
        out.addAll(splitSegment(words, end));
      }
    }
    return Lyrics(
      out,
      language: m['language'] as String? ?? '',
      length: (m['length'] as num?)?.toDouble() ?? 0,
      manual: manual,
    );
  }

  /// El json con el mismo formato que el del motor (una línea por segmento).
  String toJson() => jsonEncode({
    'language': language,
    'length': length,
    if (manual) 'manual': true,
    'lines': [
      for (final l in lines)
        {
          'start': l.start,
          'end': l.end,
          'words': [
            for (final w in l.words) [w.time, w.text],
          ],
        },
    ],
  });

  /// Todas las palabras oídas, en orden.
  List<LyricWord> get words => [for (final l in lines) ...l.words];

  /// Letra escrita por el usuario ([text], un verso por línea; las vacías se ignoran) con
  /// los tiempos de lo que se oyó: se alinean las dos listas de palabras (como un diff que
  /// admite parecidos) y cada palabra escrita toma el tiempo de la oída que le corresponde.
  /// Las que no tienen pareja se reparten entre sus vecinas.
  static Lyrics align(Lyrics heard, String text) {
    final hw = heard.words;
    final verses = [
      for (final raw in const LineSplitter().convert(text))
        if (raw.trim().isNotEmpty) raw.trim().split(RegExp(r'\s+')),
    ];
    final ww = [for (final v in verses) ...v];
    final times = List<double?>.filled(ww.length, null);
    if (hw.isNotEmpty && ww.isNotEmpty) {
      final pairs = _alignWords([for (final w in hw) w.text], ww);
      for (final (h, w) in pairs) {
        times[w] = hw[h].time;
      }
    }
    final filled = _fillTimes(times, heard.length);
    final lines = <LyricLine>[];
    var k = 0;
    for (final v in verses) {
      lines.add(LyricLine([for (final t in v) LyricWord(filled[k++], t)], 0));
    }
    final lastEnd = heard.lines.isEmpty
        ? heard.length
        : math.max(
            heard.lines.last.end,
            lines.isEmpty ? 0.0 : lines.last.start,
          );
    return Lyrics(
      [
        for (var i = 0; i < lines.length; i++)
          LyricLine(
            lines[i].words,
            i + 1 < lines.length ? lines[i + 1].start : lastEnd,
          ),
      ],
      language: heard.language,
      length: heard.length,
      manual: true,
    );
  }

  /// Pares (oída, escrita) por programación dinámica: sustituir cuesta 1 − parecido y
  /// saltarse una palabra 0,7 (así una palabra mal oída se empareja con la buena en su sitio).
  static List<(int, int)> _alignWords(List<String> a, List<String> b) {
    const gap = 0.7;
    final na = [for (final s in a) _norm(s)],
        nb = [for (final s in b) _norm(s)];
    final n = a.length, m = b.length;
    final d = List.generate(n + 1, (_) => List<double>.filled(m + 1, 0));
    for (var i = 1; i <= n; i++) {
      d[i][0] = i * gap;
    }
    for (var j = 1; j <= m; j++) {
      d[0][j] = j * gap;
    }
    for (var i = 1; i <= n; i++) {
      for (var j = 1; j <= m; j++) {
        d[i][j] = math.min(
          d[i - 1][j - 1] + 1 - _similar(na[i - 1], nb[j - 1]),
          math.min(d[i - 1][j], d[i][j - 1]) + gap,
        );
      }
    }
    final out = <(int, int)>[];
    var i = n, j = m;
    while (i > 0 && j > 0) {
      final sub = d[i - 1][j - 1] + 1 - _similar(na[i - 1], nb[j - 1]);
      if ((d[i][j] - sub).abs() < 1e-9) {
        out.add((i - 1, j - 1));
        i--;
        j--;
      } else if ((d[i][j] - (d[i - 1][j] + gap)).abs() < 1e-9) {
        i--;
      } else {
        j--;
      }
    }
    return out.reversed.toList();
  }

  /// Minúsculas, sin tildes ni signos.
  static String _norm(String s) {
    const from = 'áàäâéèëêíìïîóòöôúùüûñç', to = 'aaaaeeeeiiiioooouuuunc';
    final b = StringBuffer();
    for (final r in s.toLowerCase().runes) {
      final c = String.fromCharCode(r);
      final i = from.indexOf(c);
      if (i >= 0) {
        b.write(to[i]);
      } else if (RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(c)) {
        b.write(c);
      }
    }
    return b.toString();
  }

  /// Parecido de 0 a 1 según la distancia de edición entre letras.
  static double _similar(String a, String b) {
    if (a == b) return 1;
    if (a.isEmpty || b.isEmpty) return 0;
    var prev = List<int>.generate(b.length + 1, (j) => j);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, i);
      for (var j = 1; j <= b.length; j++) {
        cur[j] = math.min(
          prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1),
          math.min(prev[j], cur[j - 1]) + 1,
        );
      }
      prev = cur;
    }
    return 1 - prev[b.length] / math.max(a.length, b.length);
  }

  /// Tiempos de las palabras sin pareja: entre dos conocidas, repartidas por igual; en los
  /// extremos, a [_wordStep] s de la conocida más cercana. Nunca van hacia atrás.
  static List<double> _fillTimes(List<double?> t, double length) {
    final out = List<double>.filled(t.length, 0);
    final known = [
      for (var i = 0; i < t.length; i++)
        if (t[i] != null) i,
    ];
    if (known.isEmpty) {
      // Nada que alinear: repartidas por toda la canción.
      for (var i = 0; i < t.length; i++) {
        out[i] = length * i / math.max(1, t.length);
      }
      return out;
    }
    for (var i = 0; i < t.length; i++) {
      final v = t[i];
      if (v != null) {
        out[i] = v;
        continue;
      }
      final next = known.indexWhere((k) => k > i);
      final prevK = next == -1
          ? known.last
          : (next == 0 ? -1 : known[next - 1]);
      final nextK = next == -1 ? -1 : known[next];
      if (prevK < 0) {
        out[i] = math.max(0, t[nextK]! - _wordStep * (nextK - i));
      } else if (nextK < 0) {
        out[i] = t[prevK]! + _wordStep * (i - prevK);
        if (length > 0) out[i] = math.min(out[i], length);
      } else {
        out[i] =
            t[prevK]! + (t[nextK]! - t[prevK]!) * (i - prevK) / (nextK - prevK);
      }
    }
    for (var i = 1; i < out.length; i++) {
      if (out[i] < out[i - 1]) out[i] = out[i - 1];
    }
    return out;
  }

  /// Lo que oyó Whisper la primera vez: se guarda aparte al corregir, para alinear siempre
  /// contra ello y poder volver.
  static const _heardFile = 'lyrics.heard.json';

  /// Guarda la letra escrita por el usuario (ver [align]) y la devuelve.
  static Future<Lyrics> saveManual(String stemsDir, String text) async {
    final main = File('$stemsDir/lyrics.json');
    final heardFile = File('$stemsDir/$_heardFile');
    if (!heardFile.existsSync()) await main.copy(heardFile.path);
    final heard = parse(await heardFile.readAsString());
    final l = align(heard, text);
    await main.writeAsString(l.toJson(), flush: true);
    return l;
  }

  /// Vuelve a la letra sacada de la voz (null si nunca se corrigió).
  static Future<Lyrics?> restoreHeard(String stemsDir) async {
    final heardFile = File('$stemsDir/$_heardFile');
    if (!heardFile.existsSync()) return null;
    await heardFile.copy('$stemsDir/lyrics.json');
    await heardFile.delete();
    return parse(await File('$stemsDir/lyrics.json').readAsString());
  }

  /// Parte las palabras de un segmento en líneas (ver [parse]).
  static List<LyricLine> splitSegment(List<LyricWord> words, double end) {
    final groups = <List<LyricWord>>[[]];
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      if (i > 0 && groups.last.isNotEmpty) {
        final gap = w.time - words[i - 1].time;
        final capital = _startsUpper(w.text);
        if (gap >= _breakAlways || (capital && gap >= _breakWithCapital)) {
          groups.add([]);
        }
      }
      groups.last.add(w);
    }
    // Las demasiado largas, por su mayor pausa (repetido hasta que quepan).
    final fitted = <List<LyricWord>>[];
    void fit(List<LyricWord> g) {
      if (g.length <= _maxWords) {
        fitted.add(g);
        return;
      }
      var cut = 1;
      var best = -1.0;
      for (var i = 2; i < g.length - 1; i++) {
        final gap = g[i].time - g[i - 1].time;
        if (gap > best) {
          best = gap;
          cut = i;
        }
      }
      fit(g.sublist(0, cut));
      fit(g.sublist(cut));
    }

    groups.forEach(fit);
    return [
      for (var i = 0; i < fitted.length; i++)
        LyricLine(
          fitted[i],
          i + 1 < fitted.length ? fitted[i + 1].first.time : end,
        ),
    ];
  }

  static bool _startsUpper(String s) {
    if (s.isEmpty) return false;
    final c = String.fromCharCode(s.runes.first);
    return c != c.toLowerCase() && c == c.toUpperCase();
  }

  /// Línea que suena en [sec]: la última que ya empezó (−1 antes de la primera).
  int lineAt(double sec) {
    var lo = 0, hi = lines.length - 1, ans = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (lines[mid].start <= sec) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  /// Acordes que empiezan durante cada línea, sobre la palabra que se canta en ese momento.
  /// El acorde que ya sonaba al empezar la línea va sobre la primera palabra (como en un
  /// cancionero), salvo que sea el mismo que cerró la línea anterior.
  List<List<PlacedChord>> placeChords(ChordChart chart) {
    final out = <List<PlacedChord>>[];
    String? last;
    for (final line in lines) {
      final placed = <PlacedChord>[];
      final first = chart.indexAt(line.start);
      final ws = line.words;
      if (first >= 0 && !chart.chords[first].isNone) {
        final c = chart.chords[first];
        if (c.label != last) placed.add(PlacedChord(0, c));
        last = c.label;
      }
      for (var ci = first + 1; ci < chart.chords.length; ci++) {
        final c = chart.chords[ci];
        if (c.time >= line.end) break;
        if (c.isNone || c.label == last) continue;
        // Palabra que se está cantando cuando entra el acorde.
        var wi = 0;
        while (wi + 1 < ws.length && ws[wi + 1].time <= c.time) {
          wi++;
        }
        // Dos acordes sobre la misma palabra: se queda el último.
        if (placed.isNotEmpty && placed.last.word == wi) placed.removeLast();
        placed.add(PlacedChord(wi, c));
        last = c.label;
      }
      out.add(placed);
    }
    return out;
  }

  /// Lee `lyrics.json` si ya existe (null si no se ha transcrito o está dañado).
  static Future<Lyrics?> cached(String stemsDir) async {
    try {
      return parse(await File('$stemsDir/lyrics.json').readAsString());
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Transcribe la voz en otro Isolate y escribe `lyrics.json`. [onProgress] recibe de 0 a 1.
  /// [language]: «es», «en»… o «auto». Lanza StateError si falta el modelo o falla.
  static Future<Lyrics> transcribe(
    String stemsDir, {
    required String modelPath,
    required int threads,
    String language = 'auto',
    void Function(double)? onProgress,
  }) async {
    if (!File(modelPath).existsSync()) {
      throw StateError(
        tr(
          'Falta el modelo de voz ($lyricsModelFile)',
          'Missing speech model ($lyricsModelFile)',
        ),
      );
    }
    final file = File('$stemsDir/lyrics.json');
    // Una transcripción nueva deja sin sentido la guardada para corregir.
    final heard = File('$stemsDir/$_heardFile');
    if (heard.existsSync()) await heard.delete();
    final prog = calloc<Float>();
    final poll = Timer.periodic(const Duration(milliseconds: 250), (_) {
      onProgress?.call(prog.value.clamp(0.0, 1.0));
    });
    try {
      final error = await _transcribe(
        stemsDir,
        modelPath,
        file.path,
        language,
        threads,
        prog.address,
      );
      if (error != null) throw StateError(error);
      onProgress?.call(1);
      return parse(await file.readAsString());
    } finally {
      poll.cancel();
      calloc.free(prog);
    }
  }
}

/// En función aparte: el cierre que va al Isolate solo debe ver valores que se puedan enviar.
Future<String?> _transcribe(
  String stemsDir,
  String modelPath,
  String jsonPath,
  String language,
  int threads,
  int progressAddr,
) => Isolate.run(() {
  final lib = OpenStemsLib.load();
  const errLen = 512;
  final err = calloc<Uint8>(errLen).cast<Utf8>();
  final dir = stemsDir.toNativeUtf8();
  final model = modelPath.toNativeUtf8();
  final out = jsonPath.toNativeUtf8();
  final lang = language.toNativeUtf8();
  try {
    final rc = lib.lyricsTranscribe(
      dir,
      model,
      out,
      lang,
      threads,
      Pointer<Float>.fromAddress(progressAddr),
      err,
      errLen,
    );
    return rc == OsResult.ok ? null : err.toDartString();
  } finally {
    calloc.free(err);
    calloc.free(dir);
    calloc.free(model);
    calloc.free(out);
    calloc.free(lang);
  }
});
