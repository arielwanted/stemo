// Enlaces dart:ffi a la API C del motor (engine/include/openstems/openstems_c.h).
import 'dart:ffi';

import 'package:ffi/ffi.dart';

final class OsEngine extends Opaque {}

final class OsAudio extends Opaque {}

final class OsPlayer extends Opaque {}

/// Códigos de os_separate_to_wav.
abstract final class OsResult {
  static const ok = 0;
  static const cancelled = 1;
}

class OpenStemsLib {
  OpenStemsLib._(DynamicLibrary lib)
    : version = lib
          .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
            'os_version',
          ),
      open = lib
          .lookupFunction<
            Pointer<OsEngine> Function(
              Pointer<Utf8>,
              Int32,
              Int32,
              Pointer<Utf8>,
              Int32,
            ),
            Pointer<OsEngine> Function(
              Pointer<Utf8>,
              int,
              int,
              Pointer<Utf8>,
              int,
            )
          >('os_open_ex'),
      setQuality = lib
          .lookupFunction<
            Void Function(Pointer<OsEngine>, Int32, Float),
            void Function(Pointer<OsEngine>, int, double)
          >('os_set_quality'),
      separateToWav = lib
          .lookupFunction<
            Int32 Function(
              Pointer<OsEngine>,
              Pointer<Float>,
              Int64,
              Pointer<Utf8>,
            ),
            int Function(Pointer<OsEngine>, Pointer<Float>, int, Pointer<Utf8>)
          >('os_separate_to_wav'),
      engineSources = lib
          .lookupFunction<
            Int32 Function(Pointer<OsEngine>),
            int Function(Pointer<OsEngine>)
          >('os_engine_sources', isLeaf: true),
      refineOther = lib
          .lookupFunction<
            Int32 Function(Pointer<OsEngine>, Pointer<Utf8>),
            int Function(Pointer<OsEngine>, Pointer<Utf8>)
          >('os_refine_other'),
      progress = lib
          .lookupFunction<
            Double Function(Pointer<OsEngine>),
            double Function(Pointer<OsEngine>)
          >('os_progress', isLeaf: true),
      cancel = lib
          .lookupFunction<
            Void Function(Pointer<OsEngine>),
            void Function(Pointer<OsEngine>)
          >('os_cancel', isLeaf: true),
      lastError = lib
          .lookupFunction<
            Pointer<Utf8> Function(Pointer<OsEngine>),
            Pointer<Utf8> Function(Pointer<OsEngine>)
          >('os_last_error'),
      close = lib
          .lookupFunction<
            Void Function(Pointer<OsEngine>),
            void Function(Pointer<OsEngine>)
          >('os_close'),
      audioLoad = lib
          .lookupFunction<
            Pointer<OsAudio> Function(Pointer<Utf8>, Pointer<Utf8>, Int32),
            Pointer<OsAudio> Function(Pointer<Utf8>, Pointer<Utf8>, int)
          >('os_audio_load'),
      audioData = lib
          .lookupFunction<
            Pointer<Float> Function(Pointer<OsAudio>),
            Pointer<Float> Function(Pointer<OsAudio>)
          >('os_audio_data'),
      audioLength = lib
          .lookupFunction<
            Int64 Function(Pointer<OsAudio>),
            int Function(Pointer<OsAudio>)
          >('os_audio_length'),
      audioSourceRate = lib
          .lookupFunction<
            Int32 Function(Pointer<OsAudio>),
            int Function(Pointer<OsAudio>)
          >('os_audio_source_rate'),
      audioFree = lib
          .lookupFunction<
            Void Function(Pointer<OsAudio>),
            void Function(Pointer<OsAudio>)
          >('os_audio_free'),
      playerOpen = lib
          .lookupFunction<
            Pointer<OsPlayer> Function(Pointer<Utf8>, Pointer<Utf8>, Int32),
            Pointer<OsPlayer> Function(Pointer<Utf8>, Pointer<Utf8>, int)
          >('os_player_open'),
      playerLength = lib
          .lookupFunction<
            Int64 Function(Pointer<OsPlayer>),
            int Function(Pointer<OsPlayer>)
          >('os_player_length', isLeaf: true),
      playerStems = lib
          .lookupFunction<
            Int32 Function(Pointer<OsPlayer>),
            int Function(Pointer<OsPlayer>)
          >('os_player_stems', isLeaf: true),
      playerPlay = lib
          .lookupFunction<
            Int32 Function(Pointer<OsPlayer>),
            int Function(Pointer<OsPlayer>)
          >('os_player_play'),
      playerPause = lib
          .lookupFunction<
            Void Function(Pointer<OsPlayer>),
            void Function(Pointer<OsPlayer>)
          >('os_player_pause'),
      playerIsPlaying = lib
          .lookupFunction<
            Int32 Function(Pointer<OsPlayer>),
            int Function(Pointer<OsPlayer>)
          >('os_player_is_playing', isLeaf: true),
      playerSeek = lib
          .lookupFunction<
            Void Function(Pointer<OsPlayer>, Int64),
            void Function(Pointer<OsPlayer>, int)
          >('os_player_seek', isLeaf: true),
      playerPosition = lib
          .lookupFunction<
            Int64 Function(Pointer<OsPlayer>),
            int Function(Pointer<OsPlayer>)
          >('os_player_position', isLeaf: true),
      playerSetGain = lib
          .lookupFunction<
            Void Function(Pointer<OsPlayer>, Int32, Float),
            void Function(Pointer<OsPlayer>, int, double)
          >('os_player_set_gain', isLeaf: true),
      playerSetLoop = lib
          .lookupFunction<
            Void Function(Pointer<OsPlayer>, Int64, Int64),
            void Function(Pointer<OsPlayer>, int, int)
          >('os_player_set_loop', isLeaf: true),
      playerSetTempo = lib
          .lookupFunction<
            Void Function(Pointer<OsPlayer>, Float),
            void Function(Pointer<OsPlayer>, double)
          >('os_player_set_tempo', isLeaf: true),
      playerSetPitch = lib
          .lookupFunction<
            Void Function(Pointer<OsPlayer>, Float),
            void Function(Pointer<OsPlayer>, double)
          >('os_player_set_pitch', isLeaf: true),
      playerSetClicks = lib
          .lookupFunction<
            Void Function(
              Pointer<OsPlayer>,
              Pointer<Double>,
              Pointer<Uint8>,
              Int32,
            ),
            void Function(
              Pointer<OsPlayer>,
              Pointer<Double>,
              Pointer<Uint8>,
              int,
            )
          >('os_player_set_clicks'),
      playerSetClickGain = lib
          .lookupFunction<
            Void Function(Pointer<OsPlayer>, Float),
            void Function(Pointer<OsPlayer>, double)
          >('os_player_set_click_gain', isLeaf: true),
      playerSetSplit = lib
          .lookupFunction<
            Void Function(Pointer<OsPlayer>, Int32),
            void Function(Pointer<OsPlayer>, int)
          >('os_player_set_split', isLeaf: true),
      playerSetSplitGain = lib
          .lookupFunction<
            Void Function(Pointer<OsPlayer>, Int32, Float, Float),
            void Function(Pointer<OsPlayer>, int, double, double)
          >('os_player_set_split_gain', isLeaf: true),
      playerLevel = lib
          .lookupFunction<
            Float Function(Pointer<OsPlayer>, Int32),
            double Function(Pointer<OsPlayer>, int)
          >('os_player_level', isLeaf: true),
      playerWaveform = lib
          .lookupFunction<
            Int32 Function(Pointer<OsPlayer>, Int32, Pointer<Float>, Int32),
            int Function(Pointer<OsPlayer>, int, Pointer<Float>, int)
          >('os_player_waveform'),
      playerError = lib
          .lookupFunction<
            Pointer<Utf8> Function(Pointer<OsPlayer>),
            Pointer<Utf8> Function(Pointer<OsPlayer>)
          >('os_player_error'),
      playerClose = lib
          .lookupFunction<
            Void Function(Pointer<OsPlayer>),
            void Function(Pointer<OsPlayer>)
          >('os_player_close'),
      chordsDetect = lib
          .lookupFunction<
            Int32 Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Float>,
              Pointer<Utf8>,
              Int32,
            ),
            int Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Float>,
              Pointer<Utf8>,
              int,
            )
          >('os_chords_detect'),
      beatsDetect = lib
          .lookupFunction<
            Int32 Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Int32,
              Pointer<Float>,
              Pointer<Utf8>,
              Int32,
            ),
            int Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              int,
              Pointer<Float>,
              Pointer<Utf8>,
              int,
            )
          >('os_beats_detect'),
      lyricsTranscribe = lib
          .lookupFunction<
            Int32 Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Int32,
              Pointer<Float>,
              Pointer<Utf8>,
              Int32,
            ),
            int Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              int,
              Pointer<Float>,
              Pointer<Utf8>,
              int,
            )
          >('os_lyrics_transcribe'),
      mixExport = lib
          .lookupFunction<
            Int32 Function(
              Pointer<Utf8>,
              Pointer<Float>,
              Int32,
              Float,
              Float,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Int32,
            ),
            int Function(
              Pointer<Utf8>,
              Pointer<Float>,
              int,
              double,
              double,
              Pointer<Utf8>,
              Pointer<Utf8>,
              int,
            )
          >('os_mix_export');

  /// libopenstems.so va en jniLibs y arrastra libonnxruntime.so (misma carpeta).
  static OpenStemsLib load() =>
      _instance ??= OpenStemsLib._(DynamicLibrary.open('libopenstems.so'));
  static OpenStemsLib? _instance;

  final Pointer<Utf8> Function() version;

  /// os_open_ex(modelo, hilos por sesión, sesiones, err, errLen).
  final Pointer<OsEngine> Function(Pointer<Utf8>, int, int, Pointer<Utf8>, int)
  open;
  final void Function(Pointer<OsEngine>, int, double) setQuality;
  final int Function(Pointer<OsEngine>, Pointer<Float>, int, Pointer<Utf8>)
  separateToWav;

  /// 4 (htdemucs) o 6 (htdemucs_6s).
  final int Function(Pointer<OsEngine>) engineSources;

  /// Cascada: con el modelo de 6 pistas, saca guitar.wav y piano.wav de other.wav.
  final int Function(Pointer<OsEngine>, Pointer<Utf8>) refineOther;
  final double Function(Pointer<OsEngine>) progress;
  final void Function(Pointer<OsEngine>) cancel;
  final Pointer<Utf8> Function(Pointer<OsEngine>) lastError;
  final void Function(Pointer<OsEngine>) close;
  final Pointer<OsAudio> Function(Pointer<Utf8>, Pointer<Utf8>, int) audioLoad;
  final Pointer<Float> Function(Pointer<OsAudio>) audioData;
  final int Function(Pointer<OsAudio>) audioLength;
  final int Function(Pointer<OsAudio>) audioSourceRate;
  final void Function(Pointer<OsAudio>) audioFree;

  final Pointer<OsPlayer> Function(Pointer<Utf8>, Pointer<Utf8>, int)
  playerOpen;
  final int Function(Pointer<OsPlayer>) playerLength;
  final int Function(Pointer<OsPlayer>) playerStems;
  final int Function(Pointer<OsPlayer>) playerPlay;
  final void Function(Pointer<OsPlayer>) playerPause;
  final int Function(Pointer<OsPlayer>) playerIsPlaying;
  final void Function(Pointer<OsPlayer>, int) playerSeek;
  final int Function(Pointer<OsPlayer>) playerPosition;
  final void Function(Pointer<OsPlayer>, int, double) playerSetGain;
  final void Function(Pointer<OsPlayer>, int, int) playerSetLoop;
  final void Function(Pointer<OsPlayer>, double) playerSetTempo;
  final void Function(Pointer<OsPlayer>, double) playerSetPitch;
  final void Function(Pointer<OsPlayer>, Pointer<Double>, Pointer<Uint8>, int)
  playerSetClicks;
  final void Function(Pointer<OsPlayer>, double) playerSetClickGain;
  final void Function(Pointer<OsPlayer>, int) playerSetSplit;
  final void Function(Pointer<OsPlayer>, int, double, double)
  playerSetSplitGain;
  final double Function(Pointer<OsPlayer>, int) playerLevel;
  final int Function(Pointer<OsPlayer>, int, Pointer<Float>, int)
  playerWaveform;
  final Pointer<Utf8> Function(Pointer<OsPlayer>) playerError;
  final void Function(Pointer<OsPlayer>) playerClose;

  /// os_chords_detect(carpeta de pistas, json de salida, progreso o nullptr, err, errLen).
  final int Function(
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Float>,
    Pointer<Utf8>,
    int,
  )
  chordsDetect;

  /// os_beats_detect(carpeta de pistas, modelo, json de salida, hilos, progreso o nullptr,
  /// err, errLen).
  final int Function(
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    int,
    Pointer<Float>,
    Pointer<Utf8>,
    int,
  )
  beatsDetect;

  /// os_lyrics_transcribe(carpeta de pistas, modelo, json de salida, idioma, hilos,
  /// progreso o nullptr, err, errLen).
  final int Function(
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    int,
    Pointer<Float>,
    Pointer<Utf8>,
    int,
  )
  lyricsTranscribe;

  /// os_mix_export(pistas, ganancias, n, tempo, tono, salida, err, errLen).
  final int Function(
    Pointer<Utf8>,
    Pointer<Float>,
    int,
    double,
    double,
    Pointer<Utf8>,
    Pointer<Utf8>,
    int,
  )
  mixExport;
}
