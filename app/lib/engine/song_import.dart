import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'openstems_ffi.dart';
import 'stem_player.dart';

/// Reconoce las pistas de una carpeta ya separada: tanto `vocals.wav` como las que exporta la
/// app (`<título> - Voz.wav`, en español o en inglés).
final _names = {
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

const _audio = ['.wav', '.mp3', '.m4a', '.aac', '.flac', '.ogg', '.opus'];
const maxTracks = 32; // kMaxStems del motor

String? _extension(String file) {
  final low = file.toLowerCase();
  for (final e in _audio) {
    if (low.endsWith(e)) return e;
  }
  return null;
}

/// Orden «natural»: 2 antes que 10.
int _natural(String a, String b) {
  String pad(String s) => s.toLowerCase().replaceAllMapped(
    RegExp(r'\d+'),
    (m) => m[0]!.padLeft(12, '0'),
  );
  return pad(a).compareTo(pad(b));
}

/// Todos los audios de la carpeta como pistas de una secuencia: nombre a mostrar y archivo.
List<({String label, String file})> tracksInFolder(Iterable<String> files) {
  final audio = [
    for (final f in files)
      if (_extension(f) != null) f,
  ]..sort(_natural);
  var bases = [
    for (final f in audio) f.substring(0, f.length - _extension(f)!.length),
  ];
  // «Título - Bass», como exporta la app: fuera el principio que comparten todas.
  if (bases.length > 1) {
    var cut = bases.first.lastIndexOf(' - ');
    while (cut > 0 &&
        !bases.every((b) => b.startsWith(bases.first.substring(0, cut + 3)))) {
      cut = bases.first.lastIndexOf(' - ', cut - 1);
    }
    if (cut > 0) bases = [for (final b in bases) b.substring(cut + 3)];
  }
  // «01 Click», «3_Bass»: el número solo ordena, si todos lo llevan.
  final number = RegExp(r'^\d{1,2}(\s*[-_.)]\s*|\s+)(?=.)');
  final numbered = bases.every(number.hasMatch);
  return [
    for (var i = 0; i < audio.length; i++)
      (
        label: numbered ? bases[i].replaceFirst(number, '') : bases[i],
        file: audio[i],
      ),
  ];
}

/// Deja [src] (cualquier audio) en [dst] como lo quiere el mezclador: WAV de 16 bits estéreo a
/// 44,1 kHz. Si ya lo es, solo lo mueve. Bloquea: llamar desde un Isolate.
void toStemWav(String src, String dst) {
  final head = File(src).openSync();
  final h = head.readSync(36);
  head.closeSync();
  if (h.length == 36 &&
      String.fromCharCodes(h, 0, 4) == 'RIFF' &&
      String.fromCharCodes(h, 8, 16) == 'WAVEfmt ') {
    final d = ByteData.sublistView(h);
    if (d.getUint16(20, Endian.little) == 1 &&
        d.getUint16(22, Endian.little) == 2 &&
        d.getUint32(24, Endian.little) == StemPlayer.sampleRate &&
        d.getUint16(34, Endian.little) == 16) {
      File(src).renameSync(dst);
      return;
    }
  }
  final lib = OpenStemsLib.load();
  const errLen = 512;
  final err = calloc<Uint8>(errLen).cast<Utf8>();
  final path = src.toNativeUtf8();
  try {
    final audio = lib.audioLoad(path, err, errLen);
    if (audio == nullptr) throw StateError(err.toDartString());
    try {
      final n = lib.audioLength(audio); // muestras por canal, planar [2][n]
      writeWav16(dst, lib.audioData(audio).asTypedList(2 * n));
    } finally {
      lib.audioFree(audio);
    }
  } finally {
    calloc.free(err);
    calloc.free(path);
  }
  File(src).deleteSync();
}

/// [planar]: primero todo el canal izquierdo y después el derecho, en -1..1.
void writeWav16(String path, Float32List planar) {
  final n = planar.length ~/ 2;
  final header = ByteData(44);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      header.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  void u32(int at, int v) => header.setUint32(at, v, Endian.little);
  void u16(int at, int v) => header.setUint16(at, v, Endian.little);
  tag(0, 'RIFF');
  u32(4, 36 + 4 * n);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  u32(16, 16);
  u16(20, 1);
  u16(22, 2);
  u32(24, StemPlayer.sampleRate);
  u32(28, StemPlayer.sampleRate * 4);
  u16(32, 4);
  u16(34, 16);
  tag(36, 'data');
  u32(40, 4 * n);
  final out = File(path).openSync(mode: FileMode.write);
  try {
    out.writeFromSync(header.buffer.asUint8List());
    const block = 32768;
    final buf = Int16List(2 * block);
    for (var at = 0; at < n; at += block) {
      final count = n - at < block ? n - at : block;
      for (var i = 0; i < count; i++) {
        buf[2 * i] = (planar[at + i] * 32768).round().clamp(-32768, 32767);
        buf[2 * i + 1] = (planar[n + at + i] * 32768).round().clamp(
          -32768,
          32767,
        );
      }
      out.writeFromSync(buf.buffer.asUint8List(0, 4 * count));
    }
  } finally {
    out.closeSync();
  }
}

/// Canciones completas (4 pistas como mínimo) entre [files], por título y con el nombre de
/// archivo de cada pista. Los archivos sin título van con [folder].
Map<String, Map<Stem, String>> songsInFolder(
  String folder,
  Iterable<String> files,
) {
  final found = <String, Map<Stem, String>>{};
  for (final file in files) {
    final ext = _extension(file);
    if (ext == null) continue;
    final base = file.substring(0, file.length - ext.length);
    final cut = base.lastIndexOf(' - ');
    final stem = _names[base.substring(cut < 0 ? 0 : cut + 3).toLowerCase()];
    if (stem == null) continue;
    final title = cut < 0 ? folder : base.substring(0, cut);
    final stems = found[title] ??= {};
    // Con el mismo nombre en WAV y comprimido, manda el WAV.
    if (stems[stem]?.toLowerCase().endsWith('.wav') != true) stems[stem] = file;
  }
  found.removeWhere(
    (_, s) =>
        ![Stem.drums, Stem.bass, Stem.other, Stem.vocals].every(s.containsKey),
  );
  return found;
}
