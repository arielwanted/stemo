// Envoltorio Dart del reproductor nativo (os_player_*). Todas las llamadas vuelven enseguida.
import '../i18n.dart';

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'openstems_ffi.dart';

/// Una pista, en el orden del motor (índice = número de pista en la API C). O es de una canción
/// separada (las seis constantes) o de una secuencia multipista ([Stem.track]).
class Stem {
  const Stem._(this.index, this.name) : _label = null;

  /// Pista [index] (desde 0) de una secuencia: su archivo es `track01.wav`… y [label] solo se muestra.
  Stem.track(this.index, String label)
    : name = trackName(index),
      _label = label;

  static String trackName(int index) =>
      'track${'${index + 1}'.padLeft(2, '0')}';

  static const drums = Stem._(0, 'drums'), bass = Stem._(1, 'bass');
  static const other = Stem._(2, 'other'), vocals = Stem._(3, 'vocals');
  // Solo en canciones separadas en «Completo» (cascada de 6 pistas).
  static const guitar = Stem._(4, 'guitar'), piano = Stem._(5, 'piano');
  static const values = [drums, bass, other, vocals, guitar, piano];

  final int index;
  final String name; // el del archivo y la clave en mix.json
  final String? _label;

  bool get isTrack => _label != null;

  /// Clic o guía: nunca debe ir al público.
  bool get isCue => _label != null && _cue.hasMatch(_label);
  static final _cue = RegExp(
    r'(^|[^a-záéíóúñ])(click|clic|claqueta|metr[oó]nomo|metronome|metro|gu[ií]a|guide|cues?)'
    r'($|[^a-záéíóúñ])',
    caseSensitive: false,
  );

  String get label =>
      _label ??
      switch (name) {
        'drums' => tr('Batería', 'Drums'),
        'bass' => tr('Bajo', 'Bass'),
        'other' => tr('Otros', 'Other'),
        'vocals' => tr('Voz', 'Vocals'),
        'guitar' => tr('Guitarra', 'Guitar'),
        _ => tr('Piano', 'Piano'),
      };

  @override
  bool operator ==(Object other) => other is Stem && other.name == name;
  @override
  int get hashCode => name.hashCode;
}

class StemPlayer {
  StemPlayer._(this._lib, this._p, this._dir)
    : length = _lib.playerLength(_p),
      stems = _stemsOf(_dir, _lib.playerStems(_p));

  static const sampleRate = 44100;

  static List<Stem> _stemsOf(String dir, int n) {
    if (!File('$dir/${Stem.trackName(0)}.wav').existsSync()) {
      return Stem.values.take(n).toList();
    }
    var labels = const <Object?>[];
    try {
      labels = jsonDecode(File('$dir/tracks.json').readAsStringSync()) as List;
    } on Object {
      // Sin nombres: «Pista 1»…
    }
    return [
      for (var i = 0; i < n; i++)
        Stem.track(
          i,
          i < labels.length
              ? '${labels[i]}'
              : tr('Pista ${i + 1}', 'Track ${i + 1}'),
        ),
    ];
  }

  /// Secuencia importada: sin acordes, letra ni pulsos.
  bool get multitrack => stems.first.isTrack;

  /// Lanza [StateError] con el motivo si las pistas no se pueden abrir.
  factory StemPlayer.open(String stemsDir) {
    final lib = OpenStemsLib.load();
    const errLen = 512;
    final err = calloc<Uint8>(errLen).cast<Utf8>();
    final dir = stemsDir.toNativeUtf8();
    try {
      final p = lib.playerOpen(dir, err, errLen);
      if (p == nullptr) throw StateError(err.toDartString());
      return StemPlayer._(lib, p, stemsDir);
    } finally {
      calloc.free(err);
      calloc.free(dir);
    }
  }

  final OpenStemsLib _lib;
  Pointer<OsPlayer> _p;
  final String _dir;
  Future<Map<Stem, Float32List>>? _waves;
  final int length; // muestras

  /// Pistas de esta canción: las 4 de siempre o, con guitarra y piano, 6.
  final List<Stem> stems;

  Duration get duration => _toDuration(length);
  Duration get position => _toDuration(_lib.playerPosition(_p));
  int get positionFrames => _lib.playerPosition(_p);
  bool get playing => _p != nullptr && _lib.playerIsPlaying(_p) != 0;

  /// null si arranca; si no, el motivo.
  String? play() => _lib.playerPlay(_p) == OsResult.ok
      ? null
      : _lib.playerError(_p).toDartString();
  void pause() => _lib.playerPause(_p);
  void seek(Duration d) => _lib.playerSeek(_p, _toFrames(d));
  void setGain(Stem s, double gain) => _lib.playerSetGain(_p, s.index, gain);

  /// Directo: pistas en mono, izquierda (auriculares) y derecha (público) por separado.
  void setSplit(bool on) => _lib.playerSetSplit(_p, on ? 1 : 0);
  void setSplitGain(Stem s, double left, double right) =>
      _lib.playerSetSplitGain(_p, s.index, left, right);
  double level(Stem s) => _lib.playerLevel(_p, s.index);

  static const minTempo = 0.5, maxTempo = 1.5, maxPitch = 12;

  /// Velocidad sin cambiar el tono (1 = original).
  void setTempo(double tempo) => _lib.playerSetTempo(_p, tempo);

  /// Transporte en semitonos sin cambiar la velocidad.
  void setPitch(int semitones) => _lib.playerSetPitch(_p, semitones.toDouble());

  /// Metrónomo: un clic en cada pulso (segundos); el primero de cada compás, acentuado.
  /// El motor los copia: la lista se puede soltar.
  void setClicks(List<double> beats, List<double> downbeats) {
    final n = beats.length;
    final t = calloc<Double>(n == 0 ? 1 : n);
    final a = calloc<Uint8>(n == 0 ? 1 : n);
    try {
      var d = 0;
      for (var i = 0; i < n; i++) {
        t[i] = beats[i];
        while (d < downbeats.length && downbeats[d] < beats[i] - 0.03) {
          d++;
        }
        a[i] = d < downbeats.length && (downbeats[d] - beats[i]).abs() <= 0.03
            ? 1
            : 0;
      }
      _lib.playerSetClicks(_p, t, a, n);
    } finally {
      calloc.free(t);
      calloc.free(a);
    }
  }

  /// Volumen del metrónomo: 0 = apagado, 1 = normal, hasta 2.
  void setClickVolume(double v) => _lib.playerSetClickGain(_p, v);

  void setLoop(Duration? start, Duration? end) => _lib.playerSetLoop(
    _p,
    start == null ? 0 : _toFrames(start),
    end == null ? 0 : _toFrames(end),
  );
  void clearLoop() => _lib.playerSetLoop(_p, 0, 0);

  /// Forma de onda de cada pista: [blocks] picos 0..1. Se calcula una vez en otro Isolate (lee los
  /// WAV enteros) y se guarda en `waveform.f32` junto a las pistas.
  Future<Map<Stem, Float32List>> waveforms({int blocks = 800}) =>
      _waves ??= _loadWaveforms(blocks);

  Future<Map<Stem, Float32List>> _loadWaveforms(int blocks) async {
    final cache = File('$_dir/waveform.f32');
    // Una canción de 4 pistas que luego pasa a 6 tiene la caché más corta: se rehace.
    final n = stems.length * blocks;
    final count = stems.length;
    Float32List? all;
    try {
      final bytes = await cache.readAsBytes();
      if (bytes.length == n * 4) all = bytes.buffer.asFloat32List(0, n);
    } on FileSystemException {
      // Sin caché todavía.
    }
    if (all == null) {
      final addr = _p.address;
      final fresh = await Isolate.run(() {
        final lib = OpenStemsLib.load();
        final p = Pointer<OsPlayer>.fromAddress(addr);
        final buf = calloc<Float>(n);
        try {
          for (var i = 0; i < count; i++) {
            lib.playerWaveform(p, i, buf + i * blocks, blocks);
          }
          return Float32List.fromList(buf.asTypedList(n));
        } finally {
          calloc.free(buf);
        }
      });
      try {
        await cache.writeAsBytes(fresh.buffer.asUint8List(), flush: true);
      } on FileSystemException {
        // La caché es opcional.
      }
      all = fresh;
    }
    final w = all;
    return {
      for (final s in stems)
        s: Float32List.sublistView(w, s.index * blocks, (s.index + 1) * blocks),
    };
  }

  /// Cierra el reproductor (si se está calculando la forma de onda, al terminar).
  Future<void> dispose() async {
    if (_p == nullptr) return;
    final p = _p;
    _p = nullptr;
    try {
      await _waves;
    } catch (_) {
      // Da igual cómo acabó la carga de ondas: se cierra el reproductor igualmente.
    }
    _lib.playerClose(p);
  }

  static Duration _toDuration(int frames) =>
      Duration(microseconds: frames * 1000000 ~/ sampleRate);
  static int _toFrames(Duration d) => d.inMicroseconds * sampleRate ~/ 1000000;
}
