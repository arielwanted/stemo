import 'i18n.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import 'engine/beats.dart';
import 'engine/chord_shapes.dart';
import 'engine/chords.dart';
import 'engine/export.dart';
import 'engine/lyrics.dart';
import 'engine/song_mix.dart';
import 'engine/stem_player.dart';
import 'ui/chord_diagram.dart';
import 'ui/palette.dart';

/// Reproductor en 5 pestañas: Mezcla (focos por pista), Letra, Acordes, Diagramas y En vivo.
/// El transporte (forma de onda, −5 / reproducir / +5, velocidad, tono, bucle) queda fijo abajo.
class MixerScreen extends StatefulWidget {
  const MixerScreen({
    super.key,
    required this.title,
    required this.stemsDir,
    required this.modelsDir,
    required this.threads,
  });
  final String title;
  final String stemsDir;
  final String modelsDir; // para el modelo de pulsos
  final int threads;

  @override
  State<MixerScreen> createState() => _MixerScreenState();
}

final _icons = {
  Stem.vocals: Icons.mic_rounded,
  Stem.drums: Icons.album_rounded,
  Stem.bass: Icons.graphic_eq_rounded,
  Stem.other: Icons.layers_rounded,
  Stem.guitar: Icons.music_note_rounded,
  Stem.piano: Icons.piano_rounded,
};

IconData _iconOf(Stem s) =>
    _icons[s] ?? (s.isCue ? Icons.timer_outlined : Icons.music_note_rounded);

enum _StemState { playing, muted, soloed, silencedBySolo }

/// Volumen 0–200 % ↔ altura del foco 0–1: el 100 % queda a 3/4 (el foco casi lleno por defecto).
/// Flechita que devuelve un volumen a su valor de partida; apagada si ya está en él.
Widget _resetButton(
  String name,
  double value,
  ValueChanged<double> onReset, {
  double start = 1,
}) {
  final pct = (start * 100).round();
  return IconButton(
    tooltip: tr('$name: volver a $pct %', '$name: back to $pct %'),
    constraints: const BoxConstraints.tightFor(width: 44, height: 44),
    padding: EdgeInsets.zero,
    iconSize: 22,
    icon: const Icon(Icons.refresh),
    onPressed: value == start ? null : () => onReset(start),
  );
}

double _toFrac(double v) => v <= 1 ? 0.75 * v : 0.75 + 0.25 * (v - 1);
double _fromFrac(double f) {
  final c = f.clamp(0.0, 1.0);
  return c <= 0.75 ? c / 0.75 : 1 + (c - 0.75) / 0.25;
}

class _MixerScreenState extends State<MixerScreen> {
  StemPlayer? _player;
  String? _error;
  Timer? _tick;
  late final AppLifecycleListener _life;

  final _volume = <Stem, double>{};
  final _muted = <Stem>{};
  final _solo = <Stem>{};
  final _meter = <Stem, double>{};
  Float32List?
  _mixWave; // pico de las 4 pistas por bloque, para la barra de posición

  Duration _pos = Duration.zero;
  bool _playing = false;
  double? _dragFrac; // mientras se arrastra la barra de posición (0..1)
  Duration? _loopA, _loopB;
  int _tempoPct = 100; // velocidad en % (pasos de 5)
  int _pitch = 0; // semitonos
  Stem? _adjusting; // pista cuyo volumen se está deslizando
  double _dragHeight =
      0.75; // altura del foco sin redondear durante el deslizamiento

  // Directo: la salida dividida vale para toda la sesión; el volumen de cada lado (1 = el de Mezcla),
  // como el resto de la mezcla, es de cada canción.
  static bool _split = false;
  final _left = <Stem, double>{}, _right = <Stem, double>{};
  static const _platform = MethodChannel('open_stems/platform');

  ChordChart? _rawChords; // tal como los da Chordino
  ChordChart? _chords; // lo que se muestra, según [_chordLevel]
  // Elegido una vez, vale para todas las canciones de la sesión.
  static ChordLevel _chordLevel = ChordLevel.triads;
  static Instrument _instrument =
      Instrument.guitar; // por sesión, como el nivel
  final _variant = <String, int>{}; // «guitar|Am» → posición elegida
  String? _chordsError;
  final _chordsProgress = ValueNotifier<double>(0);
  BeatGrid? _beats;
  String? _beatsError;
  // Metrónomo: elegido una vez, vale para todas las canciones de la sesión.
  static bool _clickOn = false;
  static double _clickVol = 1.0;
  static bool _visualOn =
      false; // metrónomo visual (franja que se enciende en cada pulso)
  List<List<BeatSlot>>?
  _barChords; // pulsos de cada compás con su acorde, según [_chordLevel]
  final _chordScroll = ScrollController();
  int _shownRow = -2; // última fila de la cuadrícula llevada arriba
  final _taps = <double>[]; // «Marca el 1»: toques en segundos de la canción
  String? _tapMsg;
  bool _meterHelp =
      false; // «¿Para qué sirve?» abierto en el panel del metrónomo

  // Letra: se saca a petición (tarda ~1 min) y queda guardada en lyrics.json.
  Lyrics? _lyrics;
  bool _lyricsBusy = false;
  String? _lyricsError;
  final _lyricsProgress = ValueNotifier<double>(0);
  List<GlobalKey> _lineKeys = const [];
  int _shownLine = -2; // última línea llevada a la vista
  // Acordes colocados sobre la letra; se recalculan si cambia la letra o el nivel.
  (Lyrics, ChordChart, List<List<PlacedChord>>)? _placed;

  @override
  void initState() {
    super.initState();
    try {
      _player = StemPlayer.open(widget.stemsDir);
      for (final s in _player!.stems) {
        _volume[s] = 1;
        _meter[s] = 0;
        if (s.isCue) _right[s] = 0; // clic y guía: nunca al público
      }
      _restoreMix();
      _player!.setSplit(_split);
      if (_split) _keepScreenOn(true);
      _player!.waveforms().then((w) {
        final n = w.values.first.length;
        // El clic y la guía aplanarían la onda: no cuentan.
        final music = [
          for (final e in w.entries)
            if (!e.key.isCue) e.value,
        ];
        final mix = Float32List(n);
        var top = 0.0;
        for (var i = 0; i < n; i++) {
          var m = 0.0;
          for (final l in music) {
            if (l[i] > m) m = l[i];
          }
          mix[i] = m;
          if (m > top) top = m;
        }
        if (top > 0) {
          for (var i = 0; i < n; i++) {
            mix[i] /= top;
          }
        }
        if (mounted) setState(() => _mixWave = mix);
      }, onError: (_) {});
      if (!_player!.multitrack) _analyze();
    } on StateError catch (e) {
      _error = e.message;
    }
    // Sin servicio en primer plano todavía: al salir de la app se pausa.
    _life = AppLifecycleListener(
      onHide: () {
        _pause();
        _saveMix();
      },
    );
    _tick = Timer.periodic(const Duration(milliseconds: 33), (_) => _update());
  }

  /// Acordes, letra y pulsos de una canción separada.
  void _analyze() {
    ChordChart.load(widget.stemsDir, progress: _chordsProgress).then(
      (c) {
        if (mounted) {
          setState(() {
            _rawChords = c;
            _chords = c.simplified(_chordLevel);
            _barChords = null;
          });
        }
      },
      onError: (Object e) {
        if (mounted) {
          setState(() => _chordsError = e is StateError ? e.message : '$e');
        }
      },
    );
    Lyrics.cached(widget.stemsDir).then((l) {
      if (mounted && l != null) _setLyrics(l);
    });
    BeatGrid.load(
      widget.stemsDir,
      modelPath: '${widget.modelsDir}/$beatModelFile',
      threads: widget.threads,
    ).then(
      (b) {
        if (mounted) _useGrid(b);
      },
      onError: (Object e) {
        if (mounted) {
          setState(() => _beatsError = e is StateError ? e.message : '$e');
        }
      },
    );
  }

  @override
  void dispose() {
    _tick?.cancel();
    _life.dispose();
    _chordScroll.dispose();
    _chordsProgress.dispose();
    _lyricsProgress.dispose();
    _saveMix();
    if (_split) _keepScreenOn(false);
    _player?.dispose();
    super.dispose();
  }

  void _update() {
    final p = _player;
    if (p == null || !mounted) return;
    final pos = p.position;
    final playing = p.playing;
    var meters = false;
    for (final s in p.stems) {
      // Medidor con caída suave; el motor da el pico desde la última lectura.
      final v = math.max(p.level(s), _meter[s]! * 0.9);
      final shown = v < 0.002 ? 0.0 : v;
      meters |= shown != _meter[s];
      _meter[s] = shown;
    }
    // Solo se redibuja si algo cambió (en pausa no gasta batería).
    if (pos != _pos || playing != _playing || meters) {
      setState(() {
        _pos = pos;
        _playing = playing;
      });
    }
  }

  void _restoreMix() {
    final m = SongMix.load(widget.stemsDir, _player!.stems);
    _volume.addAll(m.volume);
    _left.addAll(m.left);
    _right.addAll(m.right);
    _muted.addAll(m.muted);
    _solo.addAll(m.solo);
    _tempoPct = m.tempoPct;
    _pitch = m.pitch;
    _applyGains();
    _player!.setTempo(_tempoPct / 100);
    _player!.setPitch(_pitch);
  }

  void _saveMix() {
    if (_player == null) return; // no llegó a abrirse: no pisar lo guardado
    SongMix()
      ..volume.addAll(_volume)
      ..left.addAll(_left)
      ..right.addAll(_right)
      ..muted.addAll(_muted)
      ..solo.addAll(_solo)
      ..tempoPct = _tempoPct
      ..pitch = _pitch
      ..save(widget.stemsDir);
  }

  _StemState _state(Stem s) {
    if (_solo.isNotEmpty) {
      return _solo.contains(s) ? _StemState.soloed : _StemState.silencedBySolo;
    }
    return _muted.contains(s) ? _StemState.muted : _StemState.playing;
  }

  /// Pistas en pantalla: 4, o 6 con guitarra y piano; con 6 van en 2 filas de 3.
  List<List<Stem>> get _stemRows {
    final all = Palette.ordered(_player?.stems ?? Stem.values.take(4).toList());
    return all.length > 4 ? [all.sublist(0, 3), all.sublist(3)] : [all];
  }

  bool _audible(Stem s) {
    final st = _state(s);
    return st == _StemState.playing || st == _StemState.soloed;
  }

  void _applyGains() {
    final p = _player;
    if (p == null) return;
    for (final s in p.stems) {
      final g = _audible(s) ? _volume[s]! : 0.0;
      p.setGain(s, g);
      p.setSplitGain(s, g * (_left[s] ?? 1), g * (_right[s] ?? 1));
    }
  }

  void _toggleMute(Stem s) {
    HapticFeedback.selectionClick();
    setState(() {
      if (_solo.isNotEmpty) {
        // Con algún solo activo, tocar una pista la añade o la quita del solo.
        _solo.contains(s) ? _solo.remove(s) : _solo.add(s);
      } else {
        _muted.contains(s) ? _muted.remove(s) : _muted.add(s);
      }
      _applyGains();
    });
  }

  void _toggleSolo(Stem s) {
    HapticFeedback.selectionClick();
    setState(() {
      _solo.contains(s) ? _solo.remove(s) : _solo.add(s);
      _applyGains();
    });
  }

  void _setVolume(Stem s, double v) {
    setState(() {
      _volume[s] = (v * 20).round().clamp(0, 40) / 20; // pasos de 5 %
      _applyGains();
    });
  }

  // Si la pantalla se apaga, la app se oculta y la canción se pausa: en directo no puede pasar.
  void _keepScreenOn(bool on) =>
      _platform.invokeMethod<void>('keepScreenOn', {'on': on}).ignore();

  void _setSplit(bool on) {
    HapticFeedback.selectionClick();
    setState(() => _split = on);
    _player!.setSplit(on);
    _keepScreenOn(on);
  }

  void _setSide(Map<Stem, double> side, Stem s, double v) {
    setState(() {
      side[s] = (v * 20).round() / 20; // pasos de 5 %
      _applyGains();
    });
  }

  void _togglePlay() {
    final p = _player!;
    if (p.playing) {
      p.pause();
    } else {
      final err = p.play();
      if (err != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(err)));
      }
    }
    _update();
  }

  void _pause() {
    if (_player?.playing ?? false) _player!.pause();
  }

  void _skip(int seconds) {
    final p = _player!;
    final t = p.position + Duration(seconds: seconds);
    p.seek(
      t < Duration.zero ? Duration.zero : (t > p.duration ? p.duration : t),
    );
  }

  /// Devuelve un mensaje si no se pudo.
  String? _setA() {
    setState(() {
      _loopA = _player!.position;
      if (_loopB != null && _loopB! <= _loopA!) _loopB = null;
    });
    _player!.setLoop(_loopA, _loopB);
    return null;
  }

  String? _setB() {
    final now = _player!.position;
    if (_loopA == null || now <= _loopA! + const Duration(milliseconds: 200)) {
      return tr('Pon antes el inicio (A)', 'Set the start (A) first');
    }
    setState(() => _loopB = now);
    _player!
      ..setLoop(_loopA, _loopB)
      ..seek(_loopA!);
    return null;
  }

  void _clearLoop() {
    setState(() => _loopA = _loopB = null);
    _player!.clearLoop();
  }

  void _setTempo(int pct) {
    final min = (StemPlayer.minTempo * 100).round();
    final max = (StemPlayer.maxTempo * 100).round();
    setState(() => _tempoPct = pct.clamp(min, max));
    _player!.setTempo(_tempoPct / 100);
  }

  void _setPitch(int st) {
    setState(
      () => _pitch = st.clamp(-StemPlayer.maxPitch, StemPlayer.maxPitch),
    );
    _player!.setPitch(_pitch);
  }

  void _setClick({bool? on, double? volume, bool? visual}) {
    setState(() {
      _clickOn = on ?? _clickOn;
      _visualOn = visual ?? _visualOn;
      _clickVol = (volume ?? _clickVol).clamp(0.1, 2.0);
    });
    _player?.setClickVolume(_clickOn ? _clickVol : 0);
  }

  /// Pone la cuadrícula de pulsos: clic, metrónomo visual y cuadros de acordes.
  void _useGrid(BeatGrid b) {
    _player?.setClicks(b.beats, b.downbeats);
    _player?.setClickVolume(_clickOn ? _clickVol : 0);
    setState(() {
      _beats = b;
      _barChords = null;
      _shownRow = -2;
    });
  }

  /// «Marca el 1»: un toque en el primer pulso de un compás. Con 3 que cuadren se pone el
  /// compás desde el primero hasta la marca siguiente; más toques lo afinan.
  void _tapOne(VoidCallback refresh) {
    final grid = _beats, p = _player;
    if (grid == null || p == null) return;
    final sec = p.position.inMicroseconds / 1e6;
    // Más de 6 s sin tocar (o se saltó atrás): se empieza de nuevo.
    if (_taps.isNotEmpty && (sec < _taps.last || sec - _taps.last > 6)) {
      _taps.clear();
    }
    _taps.add(sec);
    HapticFeedback.lightImpact();
    if (_taps.length < 3) {
      _tapMsg = tr(
        '${_taps.length} de 3… sigue tocando en cada 1',
        '${_taps.length} of 3… keep tapping on every 1',
      );
    } else {
      final mark = grid.markFromTaps(_taps);
      if (mark == null) {
        _taps.clear();
        _tapMsg = tr(
          'Los toques no cuadran; vuelve a empezar en un 1',
          'The taps don\'t line up; start again on a 1',
        );
      } else {
        final marks = grid.placeMark(mark, _taps.last);
        _useGrid(grid.withMarks(marks));
        _saveMarks(marks);
        _tapMsg = tr(
          '${mark.beats} pulsos por compás desde '
              '${_fmt(Duration(microseconds: (mark.at * 1e6).round()))}',
          '${mark.beats} beats per bar from ${_fmt(Duration(microseconds: (mark.at * 1e6).round()))}',
        );
      }
    }
    refresh();
  }

  void _saveMarks(List<MeterMark> marks) {
    BeatGrid.saveMarks(widget.stemsDir, marks).catchError((Object e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                tr(
                  'No se pudieron guardar las marcas: $e',
                  'Couldn\'t save the marks: $e',
                ),
              ),
            ),
          );
      }
    });
  }

  void _clearMarks(VoidCallback refresh) {
    final grid = _beats;
    if (grid == null) return;
    _taps.clear();
    _tapMsg = tr(
      'Compases como los calculó la app',
      'Bars as the app calculated them',
    );
    _useGrid(grid.withMarks(const []));
    _saveMarks(const []);
    refresh();
  }

  /// Pulsos por minuto que se oyen (siguen a la velocidad).
  int get _heardBpm => ((_beats?.bpm ?? 0) * _tempoPct / 100).round();

  static String _fmt(Duration d) => fmtTime(d);

  /// Tonalidad (siguiendo al Tono) y pulsos por minuto oídos, cuando ya se conocen.
  String get _songFacts {
    final key = _chords?.key;
    return [
      if (key != null) transposeChord(key.label, _pitch),
      if (_beats != null) '$_heardBpm BPM',
      if (_split) tr('Salida dividida', 'Split output'),
    ].join(' · ');
  }

  String get _pitchText =>
      _pitch == 0 ? '0' : (_pitch > 0 ? '+$_pitch' : '−${-_pitch}');

  @override
  Widget build(BuildContext context) {
    final p = _player;
    final t = Theme.of(context).textTheme;
    return DefaultTabController(
      length: (_player?.multitrack ?? false) ? 2 : 5,
      child: Scaffold(
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                child: Row(
                  children: [
                    const BackButton(),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              widget.title,
                              style: t.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 2,
                            ),
                          ),
                          if (_songFacts.isNotEmpty)
                            Text(
                              _songFacts,
                              style: t.bodySmall?.copyWith(
                                color: Palette.muted,
                                fontFeatures: Palette.tabular,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (p != null)
                      ValueListenableBuilder(
                        valueListenable: Export.busy,
                        builder: (context, busy, _) => IconButton(
                          tooltip: busy
                              ? tr('Exportando', 'Exporting')
                              : tr('Exportar', 'Export'),
                          onPressed: busy
                              ? null
                              : () => _sheet(context, _exportSheet),
                          icon: busy
                              ? const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.file_download_outlined),
                        ),
                      ),
                    if (p != null && !p.multitrack)
                      IconButton(
                        tooltip: tr(
                          'Opciones de letra y acordes',
                          'Lyrics and chord options',
                        ),
                        onPressed: () => _sheet(context, _optionsSheet),
                        icon: const Icon(Icons.tune_rounded),
                      ),
                  ],
                ),
              ),
              if (p == null)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    tr(
                      'No se pudieron abrir las pistas: ${_error ?? ''}',
                      'Couldn\'t open the stems: ${_error ?? ''}',
                    ),
                    style: TextStyle(color: Palette.danger),
                  ),
                )
              else ...[
                if (_visualOn && _beats != null) _visualBeat(),
                _Tabs(multitrack: p.multitrack),
                Expanded(
                  // En «En vivo» (la última) el dedo mueve volúmenes: no cambia de pestaña.
                  child: Builder(
                    builder: (context) {
                      final tabs = DefaultTabController.of(context);
                      return ListenableBuilder(
                        listenable: tabs,
                        builder: (context, _) => TabBarView(
                          physics: tabs.index == tabs.length - 1
                              ? const NeverScrollableScrollPhysics()
                              : null,
                          children: [
                            if (p.multitrack) _trackList() else _mixTab(),
                            if (!p.multitrack) ...[
                              _lyricsTab(),
                              _chordsTab(),
                              _diagramsTab(),
                            ],
                            _liveTab(),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                _transport(context, p),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Mezcla de una secuencia: una fila por pista con solo, silencio y volumen.
  Widget _trackList() {
    final muted = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Palette.muted, fontFeatures: Palette.tabular);
    Widget toggle(
      Stem s,
      String letter,
      String name,
      bool on,
      VoidCallback f,
    ) => Padding(
      padding: const EdgeInsets.only(left: 8),
      child: IconButton.filledTonal(
        tooltip: '$name ${s.label}',
        isSelected: on,
        style: IconButton.styleFrom(
          backgroundColor: on ? Palette.of(s) : Palette.raised,
          foregroundColor: on ? Palette.onFill : Palette.text,
          fixedSize: const Size(48, 48),
        ),
        onPressed: f,
        icon: Text(letter, style: const TextStyle(fontWeight: FontWeight.w700)),
      ),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      children: [
        for (final s in _player!.stems) ...[
          Row(
            children: [
              Icon(_iconOf(s), size: 20, color: Palette.of(s)),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(s.label),
                    Text('${(_volume[s]! * 100).round()} %', style: muted),
                  ],
                ),
              ),
              toggle(
                s,
                'S',
                tr('Solo', 'Solo'),
                _solo.contains(s),
                () => _toggleSolo(s),
              ),
              toggle(
                s,
                'M',
                tr('Silenciar', 'Mute'),
                !_audible(s),
                () => _toggleMute(s),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: Semantics(
                  label: s.label,
                  child: Slider(
                    max: 2,
                    value: _volume[s]!,
                    activeColor: Palette.of(s),
                    semanticFormatterCallback: (x) => '${(x * 100).round()} %',
                    onChanged: (v) => _setVolume(s, v),
                  ),
                ),
              ),
              _resetButton(s.label, _volume[s]!, (v) => _setVolume(s, v)),
            ],
          ),
        ],
      ],
    );
  }

  Widget _mixTab() {
    final rows = _stemRows;
    var order = 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(
        children: [
          for (final (r, row) in rows.indexed) ...[
            if (r > 0) const SizedBox(height: 8),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, s) in row.indexed) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(
                      child: _StemColumn(
                        stem: s,
                        state: _state(s),
                        volume: _volume[s]!,
                        level: _meter[s]!,
                        adjusting: _adjusting == s,
                        sortKey: (order++).toDouble(),
                        onTap: () => _toggleMute(s),
                        onSolo: () => _toggleSolo(s),
                        onVolume: (v) => _setVolume(s, v),
                        onAdjusting: (on) => setState(() {
                          _adjusting = on ? s : null;
                          _dragHeight = _toFrac(_volume[s]!);
                        }),
                        onDrag: (d) {
                          _dragHeight = (_dragHeight + d).clamp(0.0, 1.0);
                          _setVolume(s, _fromFrac(_dragHeight));
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  /// Pestaña En vivo: un deslizador por pista; con salida dividida, dos: izquierda =
  /// auriculares (con metrónomo), derecha = público (nunca con clic).
  Widget _liveTab() {
    final t = Theme.of(context).textTheme;
    final muted = t.bodySmall?.copyWith(color: Palette.muted);
    Widget slider(
      String label,
      double v,
      Color color,
      ValueChanged<double> onChanged,
    ) => Semantics(
      label: label,
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          tickMarkShape: SliderTickMarkShape.noTickMark,
          activeTrackColor: color,
          thumbColor: color,
          trackHeight: 8,
        ),
        child: Slider(
          max: 2,
          divisions: 40,
          value: v,
          label: '${(v * 100).round()} %',
          semanticFormatterCallback: (x) => '${(x * 100).round()} %',
          // 48 dp de alto táctil.
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
          onChanged: onChanged,
        ),
      ),
    );
    Widget side(Stem s, Map<Stem, double> levels, String name, String short) {
      final v = levels[s] ?? 1;
      // El público de clic y guía vuelve a 0, nunca a 100.
      final start = s.isCue && identical(levels, _right) ? 0.0 : 1.0;
      return Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            slider(
              '${s.label}, $name',
              v,
              Palette.of(s),
              (x) => _setSide(levels, s, x),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: ExcludeSemantics(
                    child: Text('$short ${(v * 100).round()} %', style: muted),
                  ),
                ),
                _resetButton(
                  '${s.label}, $name',
                  v,
                  (x) => _setSide(levels, s, x),
                  start: start,
                ),
              ],
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('Salida dividida', 'Split output')),
          subtitle: Text(
            _split && _playing
                ? tr('Pausa para desactivarla', 'Pause to turn it off')
                : tr(
                    'Izquierda: tus auriculares. Derecha: público, en mono y sin clic.',
                    'Left: your headphones. Right: audience, mono and no click.',
                  ),
            style: muted,
          ),
          value: _split,
          // Quitarla sonando mandaría el clic al público.
          onChanged: _split && _playing ? null : _setSplit,
        ),
        if (!_player!.multitrack)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Metrónomo', 'Metronome')),
            subtitle: Text(
              _beatsError ??
                  (_beats == null
                      ? tr('Calculando pulsos…', 'Finding the beat…')
                      : _split
                      ? tr('Solo en tus auriculares', 'Headphones only')
                      : tr('Suena en los dos lados', 'Plays on both sides')),
              style: muted,
            ),
            value: _clickOn && _beats != null,
            onChanged: _beats == null ? null : (v) => _setClick(on: v),
          ),
        if (_clickOn && _beats != null)
          Row(
            children: [
              Expanded(
                child: Slider(
                  min: 0.1,
                  max: 2,
                  value: _clickVol,
                  label: '${(_clickVol * 100).round()} %',
                  divisions: 19,
                  onChanged: (v) => _setClick(volume: v),
                ),
              ),
              _resetButton(
                tr('Metrónomo', 'Metronome'),
                _clickVol,
                (v) => _setClick(volume: v),
              ),
            ],
          ),
        for (final s in _stemRows.expand((r) => r)) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Icon(_iconOf(s), size: 20, color: Palette.of(s)),
              const SizedBox(width: 8),
              Expanded(child: Text(s.label)),
              Text(
                !_audible(s)
                    ? tr('Silenciada en Mezcla', 'Muted in Mix')
                    : _split
                    ? ''
                    : '${(_volume[s]! * 100).round()} %',
                style: muted?.copyWith(fontFeatures: Palette.tabular),
              ),
            ],
          ),
          if (_split)
            Row(
              children: [
                side(
                  s,
                  _left,
                  tr('auriculares', 'headphones'),
                  tr('Auriculares', 'Phones'),
                ),
                side(
                  s,
                  _right,
                  tr('público', 'audience'),
                  tr('Público', 'Audience'),
                ),
              ],
            )
          else
            Row(
              children: [
                Expanded(
                  child: slider(
                    s.label,
                    _volume[s]!,
                    Palette.of(s),
                    (x) => _setVolume(s, x),
                  ),
                ),
                _resetButton(s.label, _volume[s]!, (v) => _setVolume(s, v)),
              ],
            ),
        ],
      ],
    );
  }

  Widget _pills() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
    child: Column(
      children: [
        for (final row in _stemRows)
          Row(
            children: [
              for (final (i, s) in row.indexed) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: _StemPill(
                    stem: s,
                    state: _state(s),
                    onTap: () => _toggleMute(s),
                    onSolo: () => _toggleSolo(s),
                  ),
                ),
              ],
            ],
          ),
      ],
    ),
  );

  static const _cellH = 64.0, _cellGap = 8.0, _cellMinW = 76.0;
  static const _beatMinW = 40.0, _beatGap = 4.0, _barGap = 14.0;

  /// Pestaña Acordes: el que suena en grande y una cuadrícula con un cuadro por cambio de acorde
  /// (cuando haya pulsos, será un cuadro por compás). Tocar un cuadro lleva la canción ahí.
  /// Mientras no hay acordes que enseñar (calculando, error o canción sin armonía),
  /// lo que se ve en Acordes y Diagramas; null cuando ya están.
  Widget? _chordsStatus() {
    final t = Theme.of(context).textTheme;
    final chart = _chords;
    Widget? body;
    if (_chordsError != null) {
      body = _tabMessage(
        Icons.error_outline,
        tr(
          'No se pudieron reconocer los acordes',
          'Couldn\'t recognize the chords',
        ),
        _chordsError!,
      );
    } else if (chart == null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 48),
          child: ValueListenableBuilder<double>(
            valueListenable: _chordsProgress,
            builder: (context, v, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  tr('Escuchando la armonía…', 'Listening to the harmony…'),
                  style: t.titleMedium,
                ),
                const SizedBox(height: 12),
                Semantics(
                  label: tr('Reconociendo acordes', 'Recognizing chords'),
                  value: '${(v * 100).round()} %',
                  child: LinearProgressIndicator(value: v > 0 ? v : null),
                ),
                const SizedBox(height: 8),
                Text(
                  tr('Solo la primera vez.', 'Only the first time.'),
                  textAlign: TextAlign.center,
                  style: t.bodySmall?.copyWith(color: Palette.muted),
                ),
              ],
            ),
          ),
        ),
      );
    } else if (chart.isEmpty) {
      body = _tabMessage(
        Icons.music_off_outlined,
        tr('No se oyen acordes', 'No chords heard'),
        tr(
          'En el bajo y los otros instrumentos no hay armonía clara.',
          'There\'s no clear harmony in the bass and other instruments.',
        ),
      );
    }
    return body;
  }

  Widget _chordsTab() {
    return Column(
      children: [
        _pills(),
        Expanded(child: _chordsStatus() ?? _chordGrid(_chords!)),
      ],
    );
  }

  Widget _diagramsTab() {
    return Column(
      children: [
        _pills(),
        Expanded(child: _chordsStatus() ?? _diagrams(_chords!)),
      ],
    );
  }

  Widget _instrumentPicker(VoidCallback refresh) => SegmentedButton<Instrument>(
    showSelectedIcon: false,
    segments: [
      for (final i in Instrument.values)
        ButtonSegment(value: i, label: Text(i.label)),
    ],
    selected: {_instrument},
    onSelectionChanged: (v) {
      setState(() => _instrument = v.first);
      refresh();
    },
  );

  /// Posición elegida de [name] (tocar un diagrama pasa a la siguiente variante).
  ({ChordResolution? res, int index}) _shapeOf(String name) {
    final res = resolveChord(name, _instrument);
    if (res == null || !res.available) return (res: res, index: 0);
    final i = (_variant['${_instrument.name}|$name'] ?? 0) % res.shapes.length;
    return (res: res, index: i);
  }

  void _nextVariant(String name) {
    final res = resolveChord(name, _instrument);
    if (res == null || res.shapes.length < 2) return;
    final k = '${_instrument.name}|$name';
    setState(() => _variant[k] = ((_variant[k] ?? 0) + 1) % res.shapes.length);
  }

  Widget _diagrams(ChordChart chart) {
    final t = Theme.of(context).textTheme;
    final sec = _pos.inMicroseconds / 1e6;
    final ci = chart.indexAt(sec);
    var next = ci + 1;
    while (next < chart.chords.length && chart.chords[next].isNone) {
      next++;
    }
    final playing = ci >= 0 && !chart.chords[ci].isNone
        ? _chordName(chart.chords[ci])
        : null;
    final upcoming = next < chart.chords.length
        ? _chordName(chart.chords[next])
        : null;
    // En un silencio (o antes de empezar) arriba va el acorde que viene.
    final cur = playing ?? upcoming;
    final nextName = playing == null ? null : upcoming;
    // Acordes de la canción, sin repetir, en el orden en que aparecen.
    final song = <String>{
      for (final c in chart.chords)
        if (!c.isNone) _chordName(c),
    }.toList();
    final piano = _instrument.isKeyboard;

    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth - 24;
        final heroW = piano ? w : w * 0.4;
        final nextW = piano ? w * 0.42 : w * 0.3;
        // Cada tarjeta lleva 8 + 8 de margen y 2 + 2 de borde.
        final smallW = piano ? (w - 12) / 2 - 20 : (w - 36) / 4 - 20;
        return ListView(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 16),
          children: [
            if (piano)
              // El teclado ocupa todo el ancho: el que viene va arriba, junto al nombre,
              // para que se vea sin desplazar (debajo lo tapa el transporte).
              _shapeCard(
                cur,
                width: heroW,
                hero: true,
                aside: nextName == null
                    ? null
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            tr('Después', 'Next'),
                            style: t.labelLarge?.copyWith(color: Palette.muted),
                          ),
                          _shapeCard(nextName, width: nextW, dim: true),
                        ],
                      ),
              )
            else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: _shapeCard(cur, width: heroW, hero: true)),
                  const SizedBox(width: 12),
                  if (nextName != null)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr('Después', 'Next'),
                          style: t.labelLarge?.copyWith(color: Palette.muted),
                        ),
                        const SizedBox(height: 4),
                        _shapeCard(nextName, width: nextW, dim: true),
                      ],
                    ),
                ],
              ),
            const SizedBox(height: 20),
            Text(
              tr('En esta canción', 'In this song'),
              style: t.titleSmall?.copyWith(color: Palette.muted),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final name in song)
                  _shapeCard(name, width: smallW, now: name == playing),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              piano
                  ? tr(
                      'Raya amarilla: separa las dos manos · punto amarillo: la fundamental',
                      'Yellow line: splits the two hands · yellow dot: the root',
                    )
                  : _instrument == Instrument.bass
                  ? tr(
                      'La fundamental, o el bajo que pide el cifrado (C/E → E)',
                      'The root, or the bass note the chord symbol asks for (C/E → E)',
                    )
                  : tr(
                      'X no se toca · O al aire · número = dedo · toca un diagrama para otra posición',
                      'X don\'t play · O open · number = finger · tap a diagram for another position',
                    ),
              style: t.bodySmall?.copyWith(color: Palette.muted),
            ),
          ],
        );
      },
    );
  }

  Widget _shapeCard(
    String? name, {
    required double width,
    bool hero = false,
    bool now = false,
    bool dim = false,
    Widget? aside,
  }) {
    final t = Theme.of(context).textTheme;
    if (name == null) {
      return SizedBox(
        height: width * 0.8,
        child: Center(
          child: Text(
            '–',
            style: t.displaySmall?.copyWith(color: Palette.faint),
          ),
        ),
      );
    }
    final (:res, :index) = _shapeOf(name);
    final entry = res != null && res.available ? res.shapes[index] : null;
    final count = res?.shapes.length ?? 0;
    final detail = [
      if (entry != null) entry.voicing.label,
      if (count > 1) '${index + 1}/$count',
      if (res != null && !res.bassMatched)
        tr('sin ese bajo', 'without that bass'),
    ].join(' · ');
    final nameStyle = hero
        ? t.displaySmall?.copyWith(
            color: Palette.chord,
            fontWeight: FontWeight.w700,
          )
        : t.titleMedium?.copyWith(
            color: dim ? Palette.muted : Palette.text,
            fontWeight: FontWeight.w700,
          );
    final diagram = entry == null
        ? SizedBox(
            width: width,
            height: width * 0.6,
            child: Center(
              child: Text(
                tr('Sin diagrama', 'No diagram'),
                style: t.bodySmall?.copyWith(color: Palette.muted),
              ),
            ),
          )
        : VoicingDiagram(
            voicing: entry.voicing,
            instrument: _instrument,
            width: width,
            rootPc: res!.chord.rootPc,
            fingers: hero || width >= 90,
          );
    // En el piano el teclado ocupa todo el ancho y lo de debajo queda bajo el
    // transporte: el detalle va arriba, con el nombre.
    final detailOnTop = hero && _instrument.isKeyboard;
    final header = [
      Text(name, style: nameStyle),
      if (hero && res != null)
        Text(
          res.qualityLabel,
          style: t.bodyMedium?.copyWith(color: Palette.muted),
        ),
      if (detailOnTop && detail.isNotEmpty)
        Text(detail, style: t.bodySmall?.copyWith(color: Palette.muted)),
    ];
    return Semantics(
      button: count > 1,
      label:
          '$name${res == null ? '' : ', ${res.qualityLabel}'}'
          '${now ? tr(', suena ahora', ', playing now') : ''}'
          '${count > 1 ? tr(', posición ${index + 1} de $count', ', position ${index + 1} of $count') : ''}',
      onTapHint: count > 1 ? tr('otra posición', 'another position') : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: count > 1 ? () => _nextVariant(name) : null,
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
          decoration: BoxDecoration(
            color: now ? Palette.raised : null,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: now ? Palette.nowCell : Colors.transparent,
              width: 2,
            ),
          ),
          child: Column(
            crossAxisAlignment: hero
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (aside == null)
                ...header
              else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: header,
                      ),
                    ),
                    aside,
                  ],
                ),
              const SizedBox(height: 6),
              Opacity(opacity: dim ? 0.7 : 1, child: diagram),
              if (hero && !detailOnTop && detail.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  detail,
                  style: t.bodySmall?.copyWith(color: Palette.muted),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _chordLevelPicker(VoidCallback refresh) => SegmentedButton<ChordLevel>(
    showSelectedIcon: false,
    segments: [
      ButtonSegment(
        value: ChordLevel.triads,
        label: Text(tr('Sencillos', 'Simple')),
        tooltip: tr(
          'Solo mayores y menores, sin acordes de paso',
          'Only majors and minors, no passing chords',
        ),
      ),
      ButtonSegment(
        value: ChordLevel.sevenths,
        label: Text(tr('Con 7.ª', 'With 7ths')),
        tooltip: tr(
          'Mayores, menores y séptimas, sin acordes de paso',
          'Majors, minors and sevenths, no passing chords',
        ),
      ),
      ButtonSegment(
        value: ChordLevel.all,
        label: Text(tr('Todos', 'All')),
        tooltip: tr(
          'Todo lo que se reconoció, también los de paso',
          'Everything that was recognized, passing chords too',
        ),
      ),
    ],
    selected: {_chordLevel},
    onSelectionChanged: (sel) {
      setState(() {
        _chordLevel = sel.first;
        final raw = _rawChords;
        if (raw != null) _chords = raw.simplified(_chordLevel);
        _barChords = null;
        _shownRow = -2;
      });
      refresh();
    },
  );

  String _chordName(ChordEvent c) =>
      c.isNone ? '–' : transposeChord(c.label, _pitch);

  Widget _chordGrid(ChordChart chart) {
    final t = Theme.of(context).textTheme;
    final sec = _pos.inMicroseconds / 1e6;
    final ci = chart.indexAt(sec);
    // Siguiente acorde con nombre (se saltan los tramos sin acorde).
    var next = ci + 1;
    while (next < chart.chords.length && chart.chords[next].isNone) {
      next++;
    }
    final playing = ci >= 0 && !chart.chords[ci].isNone
        ? chart.chords[ci]
        : null;
    final upcoming = next < chart.chords.length
        ? _chordName(chart.chords[next])
        : null;
    // En un silencio (o antes de empezar) se ve en grande el que viene.
    final curName = playing != null ? _chordName(playing) : upcoming;
    final nextName = playing != null ? upcoming : null;

    // Con pulsos, un cuadro por compás; si no, uno por cambio de acorde.
    final grid = _beats;
    final byBar = grid != null && grid.bars.isNotEmpty;
    final barChords = byBar ? (_barChords ??= grid.chordsPerBeat(chart)) : null;
    final now = byBar ? grid.barAt(sec) : ci;
    final count = byBar ? grid.bars.length : chart.chords.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 2),
          child: Semantics(
            liveRegion: true,
            label:
                '${playing == null ? tr('Viene ${curName ?? 'nada'}', 'Next ${curName ?? 'nothing'}') : tr('Suena $curName', 'Playing $curName')}'
                '${nextName == null ? '' : tr(', después $nextName', ', then $nextName')}',
            excludeSemantics: true,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  curName ?? '–',
                  style: t.titleLarge?.copyWith(
                    color: playing == null ? Palette.muted : Palette.chord,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 14),
                if (nextName != null)
                  Flexible(
                    child: Text(
                      tr('después $nextName', 'then $nextName'),
                      style: t.bodyMedium?.copyWith(color: Palette.muted),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
          child: byBar
              ? _BeatDots(
                  beats: now >= 0 ? grid.bars[now].beats : 0,
                  current: grid.beatInBar(sec),
                  label: now >= 0
                      ? tr('Compás ${now + 1}', 'Bar ${now + 1}')
                      : '',
                )
              : Text(
                  _beatsError != null
                      ? tr('Sin compases', 'No bars')
                      : tr('Buscando los compases…', 'Finding the bars…'),
                  style: t.bodySmall?.copyWith(color: Palette.muted),
                ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              if (byBar) {
                // Compases enteros por fila: tantos como quepan con casillas de ≥ 40 px.
                final n = grid.meter > 0 ? grid.meter : 4;
                final perRow = math.max(
                  1,
                  ((box.maxWidth - 24 + _barGap) /
                          (n * (_beatMinW + _beatGap) - _beatGap + _barGap))
                      .floor(),
                );
                _followChord(now, perRow, box.maxHeight);
                final beat = grid.beatInBar(sec);
                return GridView.builder(
                  controller: _chordScroll,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: perRow,
                    mainAxisExtent: _cellH,
                    mainAxisSpacing: _cellGap,
                    crossAxisSpacing: _barGap,
                  ),
                  itemCount: count,
                  itemBuilder: (context, i) => _BarCells(
                    bar: i,
                    slots: barChords![i],
                    beat: i == now ? beat : -1,
                    past: i < now,
                    name: _chordName,
                    onTap: (t) => _player!.seek(
                      Duration(milliseconds: (t * 1000).round()),
                    ),
                  ),
                );
              }
              final cols = math.max(
                3,
                ((box.maxWidth - 24 + _cellGap) / (_cellMinW + _cellGap))
                    .floor(),
              );
              _followChord(now, cols, box.maxHeight);
              return GridView.builder(
                controller: _chordScroll,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisExtent: _cellH,
                  mainAxisSpacing: _cellGap,
                  crossAxisSpacing: _cellGap,
                ),
                itemCount: count,
                itemBuilder: (context, i) {
                  final c = chart.chords[i];
                  final start = c.time;
                  final none = c.isNone;
                  final name = _chordName(c);
                  final time = fmtTime(
                    Duration(milliseconds: (c.time * 1000).round()),
                  );
                  return _ChordCell(
                    name: name,
                    time: time,
                    none: none,
                    state: i == now
                        ? _CellState.now
                        : (i < now ? _CellState.past : _CellState.coming),
                    onTap: () => _player!.seek(
                      Duration(milliseconds: (start * 1000).round()),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  /// Al empezar cada fila, la sube arriba del todo: debajo queda a la vista lo que viene,
  /// así nunca se llega a la última fila visible sin ver la siguiente.
  void _followChord(int now, int cols, double viewport) {
    if (now < 0) return;
    final row = now ~/ cols;
    if (row == _shownRow) return;
    _shownRow = row;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_chordScroll.hasClients) return;
      final pos = _chordScroll.position;
      final target = (row * (_cellH + _cellGap)).clamp(
        0.0,
        pos.maxScrollExtent,
      );
      if ((target - pos.pixels).abs() < 1) return;
      _chordScroll.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    });
  }

  Widget _tabMessage(IconData icon, String title, String body) {
    final t = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          children: [
            Icon(icon, size: 40, color: Palette.muted),
            const SizedBox(height: 16),
            Text(title, style: t.titleMedium, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              body,
              textAlign: TextAlign.center,
              style: t.bodyMedium?.copyWith(color: Palette.muted),
            ),
          ],
        ),
      ),
    );
  }

  void _setLyrics(Lyrics l) => setState(() {
    _lyrics = l;
    _lineKeys = [for (final _ in l.lines) GlobalKey()];
    _shownLine = -2;
    _placed = null;
  });

  Future<void> _transcribe() async {
    setState(() {
      _lyricsBusy = true;
      _lyricsError = null;
      _lyricsProgress.value = 0;
    });
    try {
      final l = await Lyrics.transcribe(
        widget.stemsDir,
        modelPath: '${widget.modelsDir}/$lyricsModelFile',
        threads: widget.threads,
        // Puede acabar después de salir de la pantalla: el notificador ya estaría liberado.
        onProgress: (v) {
          if (mounted) _lyricsProgress.value = v;
        },
      );
      if (mounted) _setLyrics(l);
    } catch (e) {
      if (mounted) {
        setState(() => _lyricsError = e is StateError ? e.message : '$e');
      }
    } finally {
      if (mounted) setState(() => _lyricsBusy = false);
    }
  }

  Widget _lyricsTab() {
    final l = _lyrics;
    return Column(
      children: [
        _pills(),
        Expanded(
          child: _lyricsBusy
              ? _lyricsWorking()
              : l == null
              ? _lyricsStart()
              : l.isEmpty
              ? _lyricsEmpty()
              : _lyricsView(l),
        ),
      ],
    );
  }

  Widget _lyricsStart() {
    final t = Theme.of(context).textTheme;
    final err = _lyricsError;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          children: [
            Icon(
              err == null ? Icons.lyrics_outlined : Icons.error_outline,
              size: 40,
              color: err == null ? Palette.muted : Palette.danger,
            ),
            const SizedBox(height: 16),
            Text(
              err == null
                  ? tr('Letra con acordes', 'Lyrics with chords')
                  : tr('No se pudo sacar la letra', 'Couldn\'t get the lyrics'),
              style: t.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              err ??
                  tr(
                    'Con cada acorde sobre su palabra. Tarda un minuto y se hace '
                        'una sola vez.',
                    'Each chord above its word. Takes about a minute and is done only once.',
                  ),
              textAlign: TextAlign.center,
              style: t.bodyMedium?.copyWith(color: Palette.muted),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _transcribe,
              icon: const Icon(Icons.graphic_eq_rounded),
              label: Text(
                err == null
                    ? tr('Sacar la letra', 'Get lyrics')
                    : tr('Reintentar', 'Retry'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _lyricsWorking() {
    final t = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 48),
        child: ValueListenableBuilder<double>(
          valueListenable: _lyricsProgress,
          builder: (context, v, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                tr('Escuchando la voz…', 'Listening to the vocals…'),
                style: t.titleMedium,
              ),
              const SizedBox(height: 12),
              Semantics(
                label: tr('Sacando la letra', 'Getting the lyrics'),
                value: '${(v * 100).round()} %',
                child: LinearProgressIndicator(value: v > 0 ? v : null),
              ),
              const SizedBox(height: 8),
              Text(
                tr(
                  'Alrededor de un minuto; puedes seguir escuchando.',
                  'About a minute; you can keep listening.',
                ),
                textAlign: TextAlign.center,
                style: t.bodySmall?.copyWith(color: Palette.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _lyricsEmpty() => Column(
    children: [
      Expanded(
        child: _tabMessage(
          Icons.voice_over_off_outlined,
          tr('No se oye letra', 'No lyrics heard'),
          tr(
            'La pista de voz está casi vacía: puede que la canción sea instrumental.',
            'The vocal stem is almost empty: the song may be instrumental.',
          ),
        ),
      ),
      TextButton(
        onPressed: _transcribe,
        child: Text(tr('Volver a intentarlo', 'Try again')),
      ),
      const SizedBox(height: 8),
    ],
  );

  /// Editor de la letra: el texto actual, un verso por línea. Al guardar se alinea con lo
  /// oído para que cada palabra siga sonando a su tiempo.
  Future<void> _editLyrics(Lyrics l) async {
    final text = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) =>
            _LyricsEditor(initial: l.lines.map((x) => x.text).join('\n')),
      ),
    );
    if (text == null || !mounted) return;
    try {
      final edited = await Lyrics.saveManual(widget.stemsDir, text);
      if (mounted) _setLyrics(edited);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('No se pudo guardar: $e', 'Couldn\'t save: $e')),
          ),
        );
      }
    }
  }

  Future<void> _restoreLyrics() async {
    final l = await Lyrics.restoreHeard(widget.stemsDir);
    if (l != null && mounted) _setLyrics(l);
  }

  List<List<PlacedChord>>? _chordsOnLyrics(Lyrics l) {
    final chart = _chords;
    if (chart == null || chart.isEmpty) return null;
    final c = _placed;
    if (c != null && identical(c.$1, l) && identical(c.$2, chart)) return c.$3;
    final placed = l.placeChords(chart);
    _placed = (l, chart, placed);
    return placed;
  }

  Widget _lyricsView(Lyrics l) {
    final t = Theme.of(context).textTheme;
    final sec = _pos.inMicroseconds / 1e6;
    final now = l.lineAt(sec);
    final placed = _chordsOnLyrics(l);
    _followLine(now);
    final wordStyle = t.titleMedium?.copyWith(height: 1.25);
    final chordStyle = t.labelLarge?.copyWith(
      color: Palette.chord,
      fontWeight: FontWeight.w700,
    );
    final edit = TextButton.icon(
      onPressed: () => _editLyrics(l),
      icon: const Icon(Icons.edit_note_rounded),
      label: Text(tr('Corregir o pegar la letra', 'Edit or paste lyrics')),
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          edit,
          const SizedBox(height: 4),
          for (final (i, line) in l.lines.indexed)
            _lyricLine(
              key: _lineKeys[i],
              line: line,
              chords: placed?[i] ?? const [],
              state: i < now ? -1 : (i == now ? 0 : 1),
              sec: sec,
              wordStyle: wordStyle,
              chordStyle: chordStyle,
            ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(
              l.manual
                  ? tr(
                      'Corregida a mano; los tiempos salen de la voz.',
                      'Edited by hand; timings come from the vocals.',
                    )
                  : tr(
                      'Sacada de la voz: puede tener errores.',
                      'Taken from the vocals: may contain mistakes.',
                    ),
              style: t.bodySmall?.copyWith(color: Palette.muted),
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            children: [
              edit,
              if (l.manual)
                TextButton(
                  onPressed: _restoreLyrics,
                  child: Text(
                    tr('Volver a la de la voz', 'Restore the vocal version'),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// Una línea: palabras en fila (bajan si no caben) con su acorde encima.
  /// [state]: -1 ya cantada, 0 la que suena, 1 por venir.
  Widget _lyricLine({
    required Key key,
    required LyricLine line,
    required List<PlacedChord> chords,
    required int state,
    required double sec,
    required TextStyle? wordStyle,
    required TextStyle? chordStyle,
  }) {
    final byWord = {for (final c in chords) c.word: c.chord};
    Color colorOf(LyricWord w) => switch (state) {
      0 => w.time <= sec ? Palette.text : Palette.muted,
      -1 => Palette.faint,
      _ => Palette.muted,
    };
    final names = [for (final c in chords) _chordName(c.chord)].join(', ');
    return Semantics(
      key: key,
      button: true,
      label:
          '${line.text}${names.isEmpty ? '' : tr('. Acordes: $names', '. Chords: $names')}',
      onTapHint: tr('ir a esta línea', 'go to this line'),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _player?.seek(
          Duration(
            milliseconds: (math.max(0, line.start - 0.3) * 1000).round(),
          ),
        ),
        child: Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
          decoration: BoxDecoration(
            color: state == 0 ? Palette.raised : null,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Wrap(
            spacing: 6,
            runSpacing: 2,
            children: [
              for (final (i, w) in line.words.indexed)
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (chords.isNotEmpty)
                      Text(
                        byWord[i] == null ? ' ' : _chordName(byWord[i]!),
                        style: chordStyle,
                      ),
                    Text(
                      w.text,
                      style: wordStyle?.copyWith(
                        color: colorOf(w),
                        fontWeight: state == 0 ? FontWeight.w600 : null,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Lleva la línea que suena a la cuarta parte de arriba: debajo se ve lo que viene.
  void _followLine(int now) {
    if (now < 0 || now == _shownLine) return;
    _shownLine = now;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = now < _lineKeys.length ? _lineKeys[now].currentContext : null;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.25,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    });
  }

  Widget _transport(BuildContext context, StemPlayer p) {
    final total = p.duration.inMicroseconds;
    double frac(Duration? d) =>
        d == null || total <= 0 ? -1 : d.inMicroseconds / total;
    final cursor = _dragFrac ?? frac(_pos).clamp(0.0, 1.0);
    final shown = Duration(microseconds: (cursor * total).round());
    final tabular = Theme.of(context).textTheme.bodySmall
        ?.copyWith(fontFeatures: Palette.tabular, color: Palette.muted);
    final loopOn = _loopA != null;
    void seekTo(double f) {
      p.seek(Duration(microseconds: (f.clamp(0.0, 1.0) * total).round()));
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            slider: true,
            label: tr('Posición', 'Position'),
            value: tr(
              '${_fmt(shown)} de ${_fmt(p.duration)}',
              '${_fmt(shown)} of ${_fmt(p.duration)}',
            ),
            increasedValue: _fmt(shown + const Duration(seconds: 5)),
            decreasedValue: _fmt(shown - const Duration(seconds: 5)),
            onIncrease: () => _skip(5),
            onDecrease: () => _skip(-5),
            child: LayoutBuilder(
              builder: (context, box) {
                double at(Offset o) => o.dx / box.maxWidth;
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => seekTo(at(d.localPosition)),
                  onHorizontalDragStart: (d) => setState(
                    () => _dragFrac = at(d.localPosition).clamp(0, 1),
                  ),
                  onHorizontalDragUpdate: (d) => setState(
                    () => _dragFrac = at(d.localPosition).clamp(0, 1),
                  ),
                  onHorizontalDragEnd: (_) {
                    seekTo(_dragFrac ?? cursor);
                    setState(() => _dragFrac = null);
                  },
                  child: SizedBox(
                    height: 32,
                    width: double.infinity,
                    child: CustomPaint(
                      painter: _MixWavePainter(
                        wave: _mixWave,
                        cursor: cursor,
                        loopA: frac(_loopA),
                        loopB: frac(_loopB),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 4),
          ExcludeSemantics(
            child: Row(
              children: [
                Text(_fmt(shown), style: tabular),
                const Spacer(),
                Text('−${_fmt(p.duration - shown)}', style: tabular),
              ],
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: tr('Atrás 5 segundos', 'Back 5 seconds'),
                iconSize: 26,
                style: IconButton.styleFrom(
                  minimumSize: const Size(44, 44),
                  side: BorderSide(color: Palette.line),
                ),
                onPressed: () => _skip(-5),
                icon: const Icon(Icons.replay_5_rounded),
              ),
              const SizedBox(width: 24),
              IconButton.filled(
                iconSize: 32,
                style: IconButton.styleFrom(
                  backgroundColor: Palette.text,
                  foregroundColor: Palette.onFill,
                  minimumSize: const Size(56, 56),
                ),
                tooltip: _playing
                    ? tr('Pausa', 'Pause')
                    : tr('Reproducir', 'Play'),
                onPressed: _togglePlay,
                icon: Icon(
                  _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                ),
              ),
              const SizedBox(width: 24),
              IconButton(
                tooltip: tr('Adelante 5 segundos', 'Forward 5 seconds'),
                iconSize: 26,
                style: IconButton.styleFrom(
                  minimumSize: const Size(44, 44),
                  side: BorderSide(color: Palette.line),
                ),
                onPressed: () => _skip(5),
                icon: const Icon(Icons.forward_5_rounded),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _Tool(
                value: '$_tempoPct %',
                label: tr('Velocidad', 'Speed'),
                semantic: tr('Velocidad $_tempoPct %', 'Speed $_tempoPct %'),
                changed: _tempoPct != 100,
                onTap: () => _sheet(context, _tempoSheet),
              ),
              const SizedBox(width: 8),
              _Tool(
                value: _pitchText,
                label: tr('Tono', 'Pitch'),
                semantic: tr(
                  'Tono $_pitchText semitonos',
                  'Pitch $_pitchText semitones',
                ),
                changed: _pitch != 0,
                onTap: () => _sheet(context, _pitchSheet),
              ),
              const SizedBox(width: 8),
              _Tool(
                value: loopOn ? (_loopB == null ? 'A…' : 'A–B') : 'A–B',
                label: tr('Bucle', 'Loop'),
                semantic: loopOn
                    ? tr(
                        'Bucle de ${_fmt(_loopA!)} a ${_loopB == null ? tr('sin final', 'no end') : _fmt(_loopB!)}',
                        'Loop from ${_fmt(_loopA!)} to ${_loopB == null ? tr('sin final', 'no end') : _fmt(_loopB!)}',
                      )
                    : tr('Bucle A-B, sin activar', 'A-B loop, off'),
                changed: loopOn,
                onTap: () => _sheet(context, _loopSheet),
              ),
              if (!_player!.multitrack) ...[
                const SizedBox(width: 8),
                _Tool(
                  value: _beats == null
                      ? (_beatsError == null ? '…' : '—')
                      : '$_heardBpm',
                  label: tr('Metrónomo', 'Metronome'),
                  semantic: _beats == null
                      ? (_beatsError == null
                            ? tr(
                                'Metrónomo, calculando los pulsos',
                                'Metronome, calculating beats',
                              )
                            : tr(
                                'Metrónomo, no disponible',
                                'Metronome, not available',
                              ))
                      : _clickOn || _visualOn
                      ? tr(
                          'Metrónomo ${_clickOn && _visualOn
                              ? tr('con sonido y visual', 'with sound and light')
                              : _clickOn
                              ? tr('con sonido', 'with sound')
                              : tr('visual', 'light only')}, $_heardBpm pulsos por minuto',
                          'Metronome ${_clickOn && _visualOn
                              ? tr('con sonido y visual', 'with sound and light')
                              : _clickOn
                              ? tr('con sonido', 'with sound')
                              : tr('visual', 'light only')}, $_heardBpm beats per minute',
                        )
                      : tr('Metrónomo apagado', 'Metronome off'),
                  changed: _beats != null && (_clickOn || _visualOn),
                  onTap: () {
                    if (_beats != null) {
                      _sheet(context, _clickSheet);
                      return;
                    }
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(
                        SnackBar(
                          content: Text(
                            _beatsError == null
                                ? tr(
                                    'Calculando los pulsos de la canción…',
                                    'Calculating the song\'s beats…',
                                  )
                                : tr(
                                    'No se encontraron los pulsos',
                                    'No beats found',
                                  ),
                          ),
                        ),
                      );
                  },
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  /// Metrónomo visual: una casilla por pulso del compás; la del pulso que suena se enciende
  /// a plena luz 0,1 s y se apaga en 0,15 s (la primera, en amarillo y con su número). Franja pequeña a
  /// propósito: un destello de pantalla entera a más de 3 por segundo es peligroso.
  Widget _visualBeat() {
    final grid = _beats!;
    final sec = _pos.inMicroseconds / 1e6;
    final i = grid.beatIndexAt(sec);
    final inBar = grid.beatInBar(sec);
    final bar = grid.barAt(sec);
    final n = bar >= 0
        ? grid.bars[bar].beats.clamp(1, 12)
        : grid.meter.clamp(1, 12);
    // Tiempo desde el pulso, en tiempo oído (la canción va más lenta o más rápida).
    final since = i >= 0 ? (sec - grid.beats[i]) / (_tempoPct / 100) : 1e9;
    // Encendida del todo 0,1 s y luego se apaga en otros 0,15 s.
    final glow = _playing ? (1 - (since - 0.1) / 0.15).clamp(0.0, 1.0) : 0.0;
    return Semantics(
      label: tr('Metrónomo visual', 'Visual metronome'),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: SizedBox(
          height: 52,
          child: Row(
            children: [
              for (var k = 0; k < n; k++) ...[
                if (k > 0) const SizedBox(width: 6),
                Expanded(child: _BeatCell(k, k == inBar ? glow : 0)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Hoja inferior; [build] se redibuja con cada cambio (el estado vive en esta pantalla).
  void _sheet(BuildContext context, List<Widget> Function(VoidCallback) build) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      // Alta y con desplazamiento: si el contenido crece (p. ej. el volumen del clic al
      // encenderlo) nada queda cortado ni se sale por abajo.
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: build(() => setSheet(() {})),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _exportSheet(VoidCallback refresh) {
    final stems = _player!.stems;
    return [
      _SheetTitle(tr('Exportar', 'Export'), tr('Archivos WAV', 'WAV files')),
      ListTile(
        leading: const Icon(Icons.tune_rounded),
        title: Text(tr('La mezcla', 'The mix')),
        subtitle: Text(
          tr(
            'Como suena ahora: volumen, silencios, solo, velocidad y tono',
            'As it sounds now: volume, mutes, solo, speed and pitch',
          ),
        ),
        onTap: () => _export(mix: true),
      ),
      ListTile(
        leading: const Icon(Icons.library_music_rounded),
        title: Text(tr('Las pistas sueltas', 'Separate stems')),
        subtitle: Text(
          tr(
            '${stems.length} archivos originales en la carpeta que elijas',
            '${stems.length} original files in the folder you choose',
          ),
        ),
        onTap: () => _export(mix: false),
      ),
    ];
  }

  Future<void> _export({required bool mix}) async {
    final p = _player;
    if (p == null) return;
    // El aviso final se muestra aunque ya se haya salido de esta pantalla.
    final messenger = ScaffoldMessenger.of(context);
    Navigator.pop(context); // cierra la hoja
    final message = mix
        ? await Export.mix(
            title: widget.title,
            stemsDir: widget.stemsDir,
            filesDir: Directory(widget.modelsDir).parent.path,
            // En el orden del motor, no en el de pantalla.
            gains: [for (final s in p.stems) _audible(s) ? _volume[s]! : 0.0],
            tempo: _tempoPct / 100,
            pitch: _pitch.toDouble(),
            frames: p.length,
          )
        : await Export.stems(
            title: widget.title,
            stemsDir: widget.stemsDir,
            stems: p.stems,
          );
    if (message == null || !messenger.mounted) return;
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  List<Widget> _tempoSheet(VoidCallback refresh) => [
    _SheetTitle(
      tr('Velocidad', 'Speed'),
      tr('Sin cambiar el tono', 'Without changing pitch'),
    ),
    _StepRow(
      value: '$_tempoPct %',
      what: tr('velocidad', 'speed'),
      onMinus: () {
        _setTempo(_tempoPct - 5);
        refresh();
      },
      onPlus: () {
        _setTempo(_tempoPct + 5);
        refresh();
      },
    ),
    Slider(
      value: _tempoPct.toDouble(),
      min: StemPlayer.minTempo * 100,
      max: StemPlayer.maxTempo * 100,
      divisions: 20,
      label: '$_tempoPct %',
      semanticFormatterCallback: (v) =>
          tr('Velocidad ${v.round()} %', 'Speed ${v.round()} %'),
      onChanged: (v) {
        _setTempo(v.round());
        refresh();
      },
    ),
    TextButton.icon(
      onPressed: _tempoPct == 100
          ? null
          : () {
              _setTempo(100);
              refresh();
            },
      icon: const Icon(Icons.restart_alt),
      label: Text(tr('Velocidad original', 'Original speed')),
    ),
  ];

  List<Widget> _clickSheet(VoidCallback refresh) => [
    _SheetTitle(
      tr('Metrónomo', 'Metronome'),
      tr('$_heardBpm pulsos por minuto', '$_heardBpm beats per minute'),
    ),
    SwitchListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      secondary: const Icon(Icons.volume_up_outlined),
      title: Text(tr('Clic', 'Click')),
      subtitle: Text(
        tr(
          'El 1 de cada compás suena más fuerte',
          'Beat 1 of each bar sounds louder',
        ),
      ),
      value: _clickOn,
      onChanged: (v) {
        _setClick(on: v);
        refresh();
      },
    ),
    SwitchListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      secondary: const Icon(Icons.light_mode_outlined),
      title: Text(tr('Luz', 'Light')),
      subtitle: Text(
        tr(
          'Una franja arriba parpadea en cada pulso',
          'A strip at the top flashes on every beat',
        ),
      ),
      value: _visualOn,
      onChanged: (v) {
        _setClick(visual: v);
        refresh();
      },
    ),
    if (_clickOn) ...[
      Padding(
        padding: const EdgeInsets.only(left: 4, top: 4),
        child: Text(
          tr(
            'Volumen del clic: ${(_clickVol * 100).round()} %',
            'Click volume: ${(_clickVol * 100).round()} %',
          ),
          style: Theme.of(context).textTheme.titleSmall,
        ),
      ),
      Slider(
        value: _clickVol,
        min: 0.1,
        max: 2,
        divisions: 19,
        label: '${(_clickVol * 100).round()} %',
        semanticFormatterCallback: (v) => tr(
          'Volumen del clic ${(v * 100).round()} %',
          'Click volume ${(v * 100).round()} %',
        ),
        onChanged: (v) {
          _setClick(volume: v);
          refresh();
        },
      ),
    ],
    const Divider(height: 20),
    ..._meterSection(refresh),
  ];

  List<Widget> _meterSection(VoidCallback refresh) {
    final t = Theme.of(context).textTheme;
    final grid = _beats!;
    final bar = grid.barAt(_pos.inMicroseconds / 1e6);
    final now = bar >= 0 ? grid.bars[bar].beats : grid.meter;
    return [
      Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(tr('Compás', 'Bar'), style: t.titleMedium),
                ),
                Text(
                  '${now > 0 ? tr('Ahora: $now pulsos por compás', 'Now: $now beats per bar') : tr('Sin compás', 'No bar')}'
                  '${grid.marks.isEmpty ? '' : tr(' · marcado a mano', ' · marked by hand')}',
                  style: t.bodySmall?.copyWith(color: Palette.muted),
                ),
              ],
            ),
          ),
          TextButton.icon(
            onPressed: () {
              _meterHelp = !_meterHelp;
              refresh();
            },
            icon: Icon(
              _meterHelp ? Icons.expand_less : Icons.help_outline,
              size: 20,
            ),
            label: Text(
              _meterHelp
                  ? tr('Cerrar', 'Close')
                  : tr('¿Para qué sirve?', 'What is this for?'),
            ),
          ),
        ],
      ),
      if (_meterHelp)
        Container(
          width: double.infinity,
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Palette.text.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            tr(
              'Si en alguna parte de la canción el metrónomo no va bien, '
                  'pon la canción y toca este botón en el primer tiempo de cada '
                  'compás, 3 veces o más. La app pondrá unas marcas y lo arreglará '
                  'desde ahí.',
              'If the metronome is off somewhere in the song, play it and tap this button on the first beat of each bar, 3 times or more. The app will set marks and fix it from there.',
            ),
            style: t.bodySmall,
          ),
        ),
      const SizedBox(height: 10),
      SizedBox(
        width: double.infinity,
        height: 52,
        child: FilledButton.icon(
          onPressed: _playing ? () => _tapOne(refresh) : null,
          icon: const Icon(Icons.touch_app_outlined),
          label: Text(
            tr('Marca el 1', 'Mark the 1'),
            style: TextStyle(fontSize: 18),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Semantics(
        liveRegion: true,
        child: Text(
          _playing
              ? (_tapMsg ??
                    tr(
                      'Toca en cada 1 que oigas, 3 veces o más',
                      'Tap on every 1 you hear, 3 times or more',
                    ))
              : tr(
                  'Pon la canción para poder marcar el 1',
                  'Play the song to mark the 1',
                ),
          textAlign: TextAlign.center,
          style: t.bodySmall?.copyWith(color: Palette.muted),
        ),
      ),
      if (grid.marks.isNotEmpty)
        TextButton.icon(
          onPressed: () => _clearMarks(refresh),
          icon: const Icon(Icons.restart_alt),
          label: Text(
            grid.marks.length == 1
                ? tr('Quitar mi marca', 'Remove my mark')
                : tr(
                    'Quitar mis ${grid.marks.length} marcas',
                    'Remove my ${grid.marks.length} marks',
                  ),
          ),
        ),
    ];
  }

  /// Opciones de las pestañas Letra, Acordes y Diagramas, en un solo sitio.
  List<Widget> _optionsSheet(VoidCallback refresh) {
    final t = Theme.of(context).textTheme;
    Widget label(String s) => Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text(s, style: t.titleSmall?.copyWith(color: Palette.muted)),
    );
    return [
      _SheetTitle(tr('Opciones', 'Options')),
      label(tr('Acordes', 'Chords')),
      SizedBox(width: double.infinity, child: _chordLevelPicker(refresh)),
      label(tr('Diagramas para', 'Diagrams for')),
      SizedBox(width: double.infinity, child: _instrumentPicker(refresh)),
      if (_lyrics != null && !_lyricsBusy) ...[
        const SizedBox(height: 16),
        TextButton.icon(
          onPressed: () {
            Navigator.pop(context);
            _transcribe();
          },
          icon: const Icon(Icons.refresh_rounded),
          label: Text(tr('Volver a sacar la letra', 'Get the lyrics again')),
        ),
      ],
    ];
  }

  List<Widget> _pitchSheet(VoidCallback refresh) => [
    _SheetTitle(
      tr('Tono', 'Pitch'),
      tr(
        'En semitonos, sin cambiar la velocidad',
        'In semitones, without changing speed',
      ),
    ),
    _StepRow(
      value: _pitchText,
      what: tr('tono', 'pitch'),
      onMinus: () {
        _setPitch(_pitch - 1);
        refresh();
      },
      onPlus: () {
        _setPitch(_pitch + 1);
        refresh();
      },
    ),
    Slider(
      value: _pitch.toDouble(),
      min: -StemPlayer.maxPitch.toDouble(),
      max: StemPlayer.maxPitch.toDouble(),
      divisions: 2 * StemPlayer.maxPitch,
      label: _pitchText,
      semanticFormatterCallback: (v) =>
          tr('Tono ${v.round()} semitonos', 'Pitch ${v.round()} semitones'),
      onChanged: (v) {
        _setPitch(v.round());
        refresh();
      },
    ),
    TextButton.icon(
      onPressed: _pitch == 0
          ? null
          : () {
              _setPitch(0);
              refresh();
            },
      icon: const Icon(Icons.restart_alt),
      label: Text(tr('Tono original', 'Original pitch')),
    ),
  ];

  List<Widget> _loopSheet(VoidCallback refresh) {
    void run(String? Function() f) {
      final msg = f();
      refresh();
      if (msg != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(msg)));
      }
    }

    final state = _loopA == null
        ? tr('Sin bucle', 'No loop')
        : tr(
            'De ${_fmt(_loopA!)} a ${_loopB == null ? '…' : _fmt(_loopB!)}',
            'From ${_fmt(_loopA!)} to ${_loopB == null ? '…' : _fmt(_loopB!)}',
          );
    return [
      _SheetTitle(
        tr('Bucle A-B', 'A-B loop'),
        tr(
          'Pulsa A al inicio del trozo y B al final',
          'Press A at the start of the section and B at the end',
        ),
      ),
      Semantics(
        liveRegion: true,
        child: Text(state, style: Theme.of(context).textTheme.titleMedium),
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          Expanded(
            child: FilledButton(
              onPressed: () => run(_setA),
              child: Text(tr('A · inicio', 'A · start')),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton(
              onPressed: () => run(_setB),
              child: Text(tr('B · final', 'B · end')),
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      TextButton.icon(
        onPressed: _loopA == null
            ? null
            : () => run(() {
                _clearLoop();
                return null;
              }),
        icon: const Icon(Icons.close),
        label: Text(tr('Quitar bucle', 'Remove loop')),
      ),
    ];
  }
}

/// Selector de pestañas: una pastilla clara marca la activa.
class _Tabs extends StatelessWidget {
  const _Tabs({required this.multitrack});
  final bool multitrack;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Palette.surface,
        borderRadius: BorderRadius.circular(14),
      ),
      child: TabBar(
        dividerHeight: 0,
        indicatorSize: TabBarIndicatorSize.tab,
        indicator: BoxDecoration(
          color: Palette.text,
          borderRadius: BorderRadius.circular(10),
        ),
        labelColor: Palette.onFill,
        unselectedLabelColor: Palette.muted,
        labelStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
        unselectedLabelStyle: const TextStyle(fontSize: 12),
        labelPadding: EdgeInsets.zero,
        splashBorderRadius: BorderRadius.circular(10),
        tabs: [
          Tab(height: 40, text: tr('Mezcla', 'Mix')),
          if (!multitrack) ...[
            Tab(height: 40, text: tr('Letra', 'Lyrics')),
            Tab(height: 40, text: tr('Acordes', 'Chords')),
            Tab(height: 40, text: tr('Diagramas', 'Diagrams')),
          ],
          Tab(height: 40, text: tr('En vivo', 'Live')),
        ],
      ),
    );
  }
}

/// Una pista como foco: la columna se ilumina de abajo hasta su volumen y brilla con el nivel.
class _StemColumn extends StatelessWidget {
  const _StemColumn({
    required this.stem,
    required this.state,
    required this.volume,
    required this.level,
    required this.adjusting,
    required this.sortKey,
    required this.onTap,
    required this.onSolo,
    required this.onVolume,
    required this.onAdjusting,
    required this.onDrag,
  });

  final Stem stem;
  final _StemState state;
  final double volume, level, sortKey;
  final bool adjusting;
  final VoidCallback onTap, onSolo;
  final ValueChanged<double> onVolume;
  final ValueChanged<bool> onAdjusting;
  final ValueChanged<double>
  onDrag; // cambio de altura del foco (fracción, sin redondear)

  static Map<_StemState, String> get _stateText => {
    _StemState.playing: tr('Suena', 'Playing'),
    _StemState.muted: tr('Silenciada', 'Muted'),
    _StemState.soloed: tr('Solo', 'Solo'),
    _StemState.silencedBySolo: tr('Callada', 'Silenced'),
  };

  @override
  Widget build(BuildContext context) {
    final audible = state == _StemState.playing || state == _StemState.soloed;
    final color = Palette.of(stem);
    final bold = MediaQuery.boldTextOf(context);
    final pct = (volume * 100).round();
    final stateText = _stateText[state]!;

    return Semantics(
      container: true,
      sortKey: OrdinalSortKey(sortKey),
      label: stem.label,
      value: tr('$stateText, volumen $pct %', '$stateText, volume $pct %'),
      hint: state == _StemState.muted
          ? tr(
              'Toca dos veces para activar. Desliza arriba o abajo para el volumen',
              'Double tap to unmute. Swipe up or down for volume',
            )
          : tr(
              'Toca dos veces para silenciar. Desliza arriba o abajo para el volumen',
              'Double tap to mute. Swipe up or down for volume',
            ),
      increasedValue: '${math.min(200, pct + 5)} %',
      decreasedValue: '${math.max(0, pct - 5)} %',
      onTap: onTap,
      onIncrease: () => onVolume(volume + 0.05),
      onDecrease: () => onVolume(volume - 0.05),
      customSemanticsActions: {
        CustomSemanticsAction(
          label: state == _StemState.soloed
              ? tr('Quitar solo', 'Remove solo')
              : tr('Solo', 'Solo'),
        ): onSolo,
        CustomSemanticsAction(
          label: tr('Volumen original', 'Original volume'),
        ): () =>
            onVolume(1),
      },
      child: LayoutBuilder(
        builder: (context, box) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          onLongPress: onSolo,
          // Todo el alto de la columna = de 0 a 200 %.
          onVerticalDragStart: (_) => onAdjusting(true),
          onVerticalDragUpdate: (d) => onDrag(-d.delta.dy / box.maxHeight),
          onVerticalDragEnd: (_) => onAdjusting(false),
          onVerticalDragCancel: () => onAdjusting(false),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: CustomPaint(
              painter: _BeamPainter(
                height: _toFrac(volume),
                color: color,
                level: audible ? level : 0,
                audible: audible,
                soloed: state == _StemState.soloed,
                adjusting: adjusting,
              ),
              child: ExcludeSemantics(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 12, 6, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Icon(
                            _iconOf(stem),
                            size: 22,
                            color: audible ? color : Palette.muted,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            stem.label,
                            maxLines: 2,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: bold
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                              color: audible ? Palette.text : Palette.muted,
                              decoration: audible
                                  ? null
                                  : TextDecoration.lineThrough,
                              decorationColor: Palette.muted,
                            ),
                          ),
                          Text(
                            audible ? '$pct %' : stateText,
                            maxLines: 2,
                            style: TextStyle(
                              fontSize: 12,
                              fontFeatures: Palette.tabular,
                              fontWeight: adjusting ? FontWeight.w700 : null,
                              color: adjusting ? Palette.text : Palette.muted,
                            ),
                          ),
                          const Spacer(),
                          _ColumnButton(
                            text: 'S',
                            on: state == _StemState.soloed,
                            onColor: color,
                            onTap: onSolo,
                          ),
                          _ColumnButton(
                            text: 'M',
                            on: state == _StemState.muted,
                            onColor: Palette.text,
                            onTap: onTap,
                          ),
                        ],
                      ),
                    ),
                    Positioned(
                      top: 0,
                      right: 0,
                      child: _resetButton(stem.label, volume, onVolume),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BeamPainter extends CustomPainter {
  _BeamPainter({
    required this.height,
    required this.color,
    required this.level,
    required this.audible,
    required this.soloed,
    required this.adjusting,
  });
  final double height, level;
  final Color color;
  final bool audible, soloed, adjusting;
  final bool light = Palette.light; // para repintar al cambiar de modo

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    canvas.drawRect(r, Paint()..color = Palette.surface);
    final y = size.height * (1 - height);
    final beam = Rect.fromLTRB(0, y, size.width, size.height);
    if (audible) {
      // Brilla con el nivel: el haz se aclara un poco al sonar fuerte.
      final glow = math.min(1.0, level * 1.6);
      // En claro aclararlo lo borraría sobre blanco: allí solo gana opacidad.
      final base = light
          ? color
          : Color.lerp(color, Colors.white, glow * 0.25)!;
      canvas.drawRect(
        beam,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              base.withValues(alpha: 0.85 + 0.15 * glow),
              base.withValues(alpha: 0.22 + (light ? 0.3 : 0.1) * glow),
            ],
          ).createShader(beam),
      );
    } else {
      canvas.drawRect(
        beam,
        Paint()..color = Palette.line.withValues(alpha: 0.6),
      );
    }
    // Marca del 100 %.
    final ref = size.height * 0.25;
    canvas.drawLine(
      Offset(0, ref),
      Offset(10, ref),
      Paint()
        ..color = Palette.muted
        ..strokeWidth = 1.5,
    );
    if (audible) {
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width, y),
        Paint()
          ..color = light ? color : Colors.white
          ..strokeWidth = adjusting ? 3.5 : 2,
      );
    }
    if (soloed) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(r.deflate(1.5), const Radius.circular(15)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_BeamPainter o) =>
      o.light != light ||
      o.height != height ||
      o.color != color ||
      o.level != level ||
      o.audible != audible ||
      o.soloed != soloed ||
      o.adjusting != adjusting;
}

class _ColumnButton extends StatelessWidget {
  const _ColumnButton({
    required this.text,
    required this.on,
    required this.onColor,
    required this.onTap,
  });
  final String text;
  final bool on;
  final Color onColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // 32 dp visibles dentro de 44 dp táctiles.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Material(
          color: on ? onColor : Palette.bg.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: SizedBox(
              height: 32,
              child: Center(
                child: Text(
                  text,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: on ? Palette.onFill : Palette.text,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _CellState { past, now, coming }

/// Un compás de la cuadrícula de acordes: una casilla por pulso. El acorde va en el pulso
/// donde entra; las demás casillas, vacías. El pulso que suena, en amarillo.
class _BarCells extends StatelessWidget {
  const _BarCells({
    required this.bar,
    required this.slots,
    required this.beat,
    required this.past,
    required this.name,
    required this.onTap,
  });
  final int bar, beat; // beat: pulso que suena (-1 si no es este compás)
  final List<BeatSlot> slots;
  final bool past;
  final String Function(ChordEvent) name;
  final void Function(double) onTap;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var k = 0; k < slots.length; k++) ...[
          if (k > 0) const SizedBox(width: 4),
          Expanded(child: _beatCell(k)),
        ],
      ],
    );
  }

  Widget _beatCell(int k) {
    final c = slots[k].chord;
    final label = c == null ? null : (c.isNone ? '–' : name(c));
    final isNow = k == beat;
    final Color fg = isNow
        ? Palette.onFill
        : (past || c == null || c.isNone ? Palette.faint : Palette.text);
    return Semantics(
      button: true,
      selected: isNow,
      label: tr(
        'Compás ${bar + 1}, pulso ${k + 1}'
            '${label == null ? '' : ', ${c!.isNone ? tr('sin acorde', 'no chord') : label}'}'
            '${isNow ? tr(', suena ahora', ', playing now') : ''}',
        'Bar ${bar + 1}, beat ${k + 1}${label == null ? '' : ', ${c!.isNone ? tr('sin acorde', 'no chord') : label}'}${isNow ? tr(', suena ahora', ', playing now') : ''}',
      ),
      hint: tr('Toca para ir ahí', 'Tap to jump there'),
      excludeSemantics: true,
      child: Material(
        color: isNow
            ? Palette.nowCell
            : (label == null ? Palette.bg : Palette.surface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: isNow ? Palette.nowCell : Palette.line),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => onTap(slots[k].time),
          child: Stack(
            children: [
              if (k == 0)
                Positioned(
                  left: 5,
                  top: 3,
                  child: Text(
                    '${bar + 1}',
                    style: TextStyle(
                      fontSize: 10,
                      color: isNow ? Palette.onFill : Palette.muted,
                      fontFeatures: Palette.tabular,
                    ),
                  ),
                ),
              if (label != null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      label,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: label.length > 4 ? 14 : 17,
                        height: 1.05,
                        fontWeight: FontWeight.w700,
                        color: fg,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Un cuadro de la cuadrícula de acordes: el que suena, en amarillo; los pasados, apagados.
class _ChordCell extends StatelessWidget {
  const _ChordCell({
    required this.name,
    required this.time,
    required this.none,
    required this.state,
    required this.onTap,
  });
  final String name, time;
  final bool none;
  final _CellState state;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isNow = state == _CellState.now;
    final fg = isNow
        ? Palette.onFill
        : (state == _CellState.past || none ? Palette.faint : Palette.text);
    return Semantics(
      button: true,
      selected: isNow,
      label: tr(
        '${none ? tr('Sin acorde', 'No chord') : name}, en $time${isNow ? tr(', suena ahora', ', playing now') : ''}',
        '${none ? tr('Sin acorde', 'No chord') : name}, at $time${isNow ? tr(', suena ahora', ', playing now') : ''}',
      ),
      hint: tr('Toca para ir ahí', 'Tap to jump there'),
      excludeSemantics: true,
      child: Material(
        color: isNow ? Palette.nowCell : Palette.surface,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                name,
                maxLines: 2,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: name.contains(' ') ? 15 : 18,
                  height: 1.1,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
              Text(
                time,
                style: TextStyle(
                  fontSize: 11,
                  color: isNow ? Palette.onFill : Palette.muted,
                  fontFeatures: Palette.tabular,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Pista en pequeño (pestañas Letra, Acordes y Diagramas): silenciar sin volver a Mezcla.
class _StemPill extends StatelessWidget {
  const _StemPill({
    required this.stem,
    required this.state,
    required this.onTap,
    required this.onSolo,
  });
  final Stem stem;
  final _StemState state;
  final VoidCallback onTap, onSolo;

  @override
  Widget build(BuildContext context) {
    final audible = state == _StemState.playing || state == _StemState.soloed;
    final color = Palette.of(stem);
    final soloed = state == _StemState.soloed;
    final label = switch (state) {
      _StemState.playing => 'suena',
      _StemState.muted => 'silenciada',
      _StemState.soloed => tr('en solo', 'soloed'),
      _StemState.silencedBySolo => 'callada',
    };
    return Semantics(
      button: true,
      label: '${stem.label}, $label',
      hint: tr(
        'Toca para silenciar o activar; mantén para solo',
        'Tap to mute or unmute; hold to solo',
      ),
      excludeSemantics: true,
      // 32 dp visibles dentro de 38 dp táctiles: las dos filas van juntas.
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onSolo,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Material(
            color: Palette.surface,
            shape: StadiumBorder(
              side: soloed
                  ? BorderSide(color: color, width: 2)
                  : BorderSide.none,
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: onTap,
              onLongPress: onSolo,
              child: SizedBox(
                height: 32,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: audible ? color : Palette.line,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        stem.label,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: 12,
                          color: audible ? Palette.text : Palette.muted,
                          decoration: audible
                              ? null
                              : TextDecoration.lineThrough,
                          decorationColor: Palette.muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Barra de posición: la forma de onda de la canción entera; lo sonado en claro, el bucle en amarillo.
class _MixWavePainter extends CustomPainter {
  _MixWavePainter({
    required this.wave,
    required this.cursor,
    required this.loopA,
    required this.loopB,
  });
  final Float32List? wave;
  final double cursor, loopA, loopB;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height, mid = h / 2;
    if (loopA >= 0) {
      final b = loopB >= 0 ? loopB : cursor.clamp(loopA, 1.0);
      canvas.drawRRect(
        RRect.fromLTRBR(loopA * w, 0, b * w, h, const Radius.circular(4)),
        Paint()..color = Palette.chord.withValues(alpha: 0.18),
      );
    }
    final data = wave;
    final played = Paint()..color = Palette.text;
    final rest = Paint()..color = Palette.faint;
    if (data == null || data.isEmpty) {
      canvas.drawRect(Rect.fromLTRB(0, mid - 1.5, w, mid + 1.5), rest);
      canvas.drawRect(
        Rect.fromLTRB(0, mid - 1.5, cursor * w, mid + 1.5),
        played,
      );
    } else {
      const bar = 3.0; // píxeles por barra (2 + 1 de hueco)
      final bars = math.max(1, (w / bar).floor());
      for (var i = 0; i < bars; i++) {
        final a = i * data.length ~/ bars;
        final e = math.max(a + 1, (i + 1) * data.length ~/ bars);
        var peak = 0.0;
        for (var j = a; j < e; j++) {
          if (data[j] > peak) peak = data[j];
        }
        final y = math.max(1.0, math.min(1.0, peak) * (mid - 2));
        final x = i * bar;
        canvas.drawRRect(
          RRect.fromLTRBR(
            x,
            mid - y,
            x + bar - 1,
            mid + y,
            const Radius.circular(1),
          ),
          (x + bar / 2) / w <= cursor ? played : rest,
        );
      }
    }
    final x = cursor * w;
    canvas.drawRRect(
      RRect.fromLTRBR(x - 1.5, 0, x + 1.5, h, const Radius.circular(1.5)),
      Paint()..color = Palette.chord,
    );
  }

  @override
  bool shouldRepaint(_MixWavePainter o) =>
      o.wave != wave ||
      o.cursor != cursor ||
      o.loopA != loopA ||
      o.loopB != loopB;
}

/// Herramienta del transporte: valor arriba, nombre abajo; en claro si se ha cambiado.
class _Tool extends StatelessWidget {
  const _Tool({
    required this.value,
    required this.label,
    required this.semantic,
    required this.changed,
    required this.onTap,
  });
  final String value, label, semantic;
  final bool changed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = changed ? Palette.onFill : Palette.text;
    return Expanded(
      child: Semantics(
        button: true,
        label: semantic,
        excludeSemantics: true,
        child: Material(
          color: changed ? Palette.text : Palette.surface,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      value,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: fg,
                        fontFeatures: Palette.tabular,
                      ),
                    ),
                    Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: 11,
                        color: changed ? Palette.onFill : Palette.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SheetTitle extends StatelessWidget {
  const _SheetTitle(this.title, [this.subtitle]);
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        children: [
          Semantics(
            header: true,
            child: Text(
              title,
              style: subtitle == null ? t.titleMedium : t.titleLarge,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle!,
              textAlign: TextAlign.center,
              style: t.bodyMedium?.copyWith(color: Palette.muted),
            ),
          ],
        ],
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.value,
    required this.what,
    required this.onMinus,
    required this.onPlus,
  });
  final String value, what;
  final VoidCallback onMinus, onPlus;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton.outlined(
          tooltip: tr('Bajar $what', 'Decrease $what'),
          onPressed: onMinus,
          icon: const Icon(Icons.remove),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 110),
          child: Semantics(
            liveRegion: true,
            child: Text(
              value,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
        IconButton.outlined(
          tooltip: tr('Subir $what', 'Increase $what'),
          onPressed: onPlus,
          icon: const Icon(Icons.add),
        ),
      ],
    );
  }
}

/// Casilla del metrónomo visual; [glow] de 0 (apagada) a 1 (recién sonado el pulso).
class _BeatCell extends StatelessWidget {
  const _BeatCell(this.index, this.glow);
  final int index;
  final double glow;

  @override
  Widget build(BuildContext context) {
    final strong = index == 0;
    final on = strong ? Palette.chord : Palette.text;
    final fill = Color.lerp(Palette.raised, on, glow)!;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(8),
        // En claro, el halo oscuro de los pulsos 2.º y siguientes ensucia.
        boxShadow: glow > 0 && (strong || !Palette.light)
            ? [
                BoxShadow(
                  color: on.withValues(alpha: 0.7 * glow),
                  blurRadius: 18,
                  spreadRadius: 2,
                ),
              ]
            : null,
        border: Border.all(
          color: strong ? Palette.chord.withValues(alpha: 0.6) : Palette.line,
          width: strong ? 2 : 1,
        ),
      ),
      child: Center(
        child: Text(
          '${index + 1}',
          style: TextStyle(
            fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
            fontSize: strong ? 22 : 18,
            color: glow > 0.5 ? Palette.onFill : Palette.muted,
            fontFeatures: Palette.tabular,
          ),
        ),
      ),
    );
  }
}

/// Pulsos del compás que suena: un punto por pulso, el actual encendido.
class _BeatDots extends StatelessWidget {
  const _BeatDots({
    required this.beats,
    required this.current,
    required this.label,
  });
  final int beats, current;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final n = beats.clamp(0, 8);
    return Semantics(
      label: current >= 0
          ? tr('$label, pulso ${current + 1}', '$label, beat ${current + 1}')
          : label,
      excludeSemantics: true,
      child: Row(
        children: [
          for (var i = 0; i < n; i++)
            Container(
              width: i == 0 ? 14 : 10,
              height: i == 0 ? 14 : 10,
              margin: const EdgeInsets.only(right: 8),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: i == current ? Palette.chord : Colors.transparent,
                border: Border.all(
                  color: i == current ? Palette.chord : Palette.faint,
                  width: 2,
                ),
              ),
            ),
          if (n > 0) const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: t.bodySmall?.copyWith(
                color: Palette.muted,
                fontFeatures: Palette.tabular,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Pantalla para pegar o corregir la letra.
class _LyricsEditor extends StatefulWidget {
  const _LyricsEditor({required this.initial});
  final String initial;

  @override
  State<_LyricsEditor> createState() => _LyricsEditorState();
}

class _LyricsEditorState extends State<_LyricsEditor> {
  late final _ctrl = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  bool get _empty => _ctrl.text.trim().isEmpty;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Corregir la letra', 'Edit lyrics')),
        actions: [
          TextButton(
            onPressed: () => setState(_ctrl.clear),
            child: Text(tr('Vaciar', 'Clear')),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ListenableBuilder(
              listenable: _ctrl,
              builder: (context, _) => FilledButton(
                onPressed: _empty
                    ? null
                    : () => Navigator.of(context).pop(_ctrl.text),
                child: Text(tr('Guardar', 'Save')),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr(
                  'Un verso por línea. Puedes pegar la letra entera: los tiempos '
                      'se ajustan solos a lo que se oye.',
                  'One line per verse. You can paste the whole lyrics: timings adjust to what is heard.',
                ),
                style: t.bodyMedium?.copyWith(color: Palette.muted),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  maxLines: null,
                  expands: true,
                  keyboardType: TextInputType.multiline,
                  textAlignVertical: TextAlignVertical.top,
                  style: t.titleMedium?.copyWith(height: 1.4),
                  decoration: InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: tr('Pega aquí la letra', 'Paste the lyrics here'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
