// Una separación de principio a fin en un Isolate aparte (las llamadas al motor bloquean).
//
// Reparto de responsabilidades, para que nunca se use un motor ya cerrado:
//  - el Isolate abre el motor, decodifica y separa; al acabar, NO cierra el motor;
//  - el hilo principal consulta os_progress / llama a os_cancel mientras dura, y al recibir el
//    resultado deja de consultar y cierra el motor él mismo.
//  - Completo (6 pistas) añade una 2.ª pasada: al acabar la 1.ª, el Isolate avisa y ESPERA a que el
//    hilo principal cierre el motor de 4 pistas (RAM) antes de abrir el de 6; cancelar o fallar en
//    la 2.ª pasada deja la canción con sus 4 pistas (decidido con el usuario).
import '../i18n.dart';

import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'openstems_ffi.dart';

enum JobPhase {
  loadingModel,
  decoding,
  separating,
  refining, // 2.ª pasada de Completo: guitarra y piano
  done,
  cancelled,
  failed,
}

/// Parte del tiempo total que se lleva la 1.ª pasada en Completo
/// (Xiaomi, 2 × 4 hilos: 12,5 s + 11,1 s por cada 30 s de canción).
const _firstPassShare = 0.53;

class JobState {
  const JobState(
    this.phase, {
    this.progress = 0,
    this.error,
    this.audioSeconds,
    this.sourceRate,
    this.twoPasses = false,
    this.refineOnly = false,
    this.note,
  });

  final JobPhase phase;
  final double progress; // 0..1 de la pasada en curso (separating / refining)
  final String? error;
  final double? audioSeconds;
  final int? sourceRate;
  final bool twoPasses;

  /// Solo la 2.ª pasada, sobre una canción que ya tenía 4 pistas («Pasar a Completo»).
  final bool refineOnly;

  /// Al acabar: aviso suave (p. ej. «se quedó con 4 pistas»).
  final String? note;

  bool get running => phase.index <= JobPhase.refining.index;

  /// Progreso del trabajo entero, 0..1 (con 2 pasadas, cada una con su peso).
  double get overall {
    if (!twoPasses) return progress;
    return switch (phase) {
      JobPhase.separating => progress * _firstPassShare,
      JobPhase.refining => _firstPassShare + progress * (1 - _firstPassShare),
      JobPhase.done => 1,
      _ => 0,
    };
  }

  JobState copyWith({JobPhase? phase, double? progress, String? note}) =>
      JobState(
        phase ?? this.phase,
        progress: progress ?? this.progress,
        error: error,
        audioSeconds: audioSeconds,
        sourceRate: sourceRate,
        twoPasses: twoPasses,
        refineOnly: refineOnly,
        note: note ?? this.note,
      );
}

class SeparationJob {
  SeparationJob._();

  final _states = StreamController<JobState>.broadcast();
  Stream<JobState> get states => _states.stream;
  JobState _state = const JobState(JobPhase.loadingModel);
  JobState get state => _state;

  Pointer<OsEngine> _engine = nullptr;
  bool _cancelRequested = false;
  Timer? _poll;

  /// [refineModelPath]: modelo de 6 pistas para la 2.ª pasada (Completo); null = 4 pistas.
  static SeparationJob start({
    required String modelPath,
    String? refineModelPath,
    required String audioPath,
    required String outDir,
    required int threads,
    int workers = 1,
    int shifts = 1,
    double overlap = 0.25,
  }) {
    final job = SeparationJob._();
    job._state = JobState(
      JobPhase.loadingModel,
      twoPasses: refineModelPath != null,
    );
    job._run(
      _Args(
        modelPath,
        refineModelPath,
        audioPath,
        outDir,
        threads,
        workers,
        shifts,
        overlap,
      ),
    );
    return job;
  }

  /// «Pasar a Completo»: saca guitarra y piano del other.wav de una canción ya separada.
  /// Si se cancela o falla, la canción sigue con sus 4 pistas (el motor no toca other.wav
  /// hasta el final).
  static SeparationJob refine({
    required String refineModelPath,
    required String outDir,
    required int threads,
    int workers = 1,
  }) {
    final job = SeparationJob._();
    job._state = const JobState(JobPhase.loadingModel, refineOnly: true);
    job._run(
      _Args(null, refineModelPath, null, outDir, threads, workers, 1, 0.25),
    );
    return job;
  }

  /// Se aplica en cuanto empieza la separación (decodificar no se puede interrumpir).
  void cancel() {
    _cancelRequested = true;
    if (_engine != nullptr) OpenStemsLib.load().cancel(_engine);
  }

  Future<void> _run(_Args args) async {
    final port = ReceivePort();
    _emit(_state);
    // onExit manda null: si el Isolate muere sin dar resultado, no se queda colgado.
    await Isolate.spawn(
      _worker,
      (args, port.sendPort),
      onExit: port.sendPort,
      errorsAreFatal: true,
      debugName: 'separacion',
    );
    await for (final msg in port) {
      final m =
          (msg as Map<String, Object?>?) ??
          {
            'type': 'result',
            'error': tr(
              'el proceso de separación terminó de golpe',
              'the separation process ended unexpectedly',
            ),
          };
      switch (m['type']) {
        case 'engine':
          _engine = Pointer.fromAddress(m['address']! as int);
          _emit(_state.copyWith(phase: JobPhase.decoding));
        case 'separating':
          _emit(
            JobState(
              JobPhase.separating,
              audioSeconds: m['seconds'] as double?,
              sourceRate: m['rate'] as int?,
              twoPasses: _state.twoPasses,
            ),
          );
          _startPolling();
        case 'firstPassDone':
          // Las 4 pistas ya están: se cierra este motor antes de abrir el de 6.
          _stopPolling();
          _closeEngine();
          final go = !_cancelRequested;
          (m['ack']! as SendPort).send(go);
          if (go) _emit(_state.copyWith(phase: JobPhase.refining, progress: 0));
        case 'refineEngine':
          _engine = Pointer.fromAddress(m['address']! as int);
          if (_state.refineOnly) {
            _emit(_state.copyWith(phase: JobPhase.refining, progress: 0));
          }
          _startPolling();
        case 'result':
          _finish(m);
          port.close();
      }
    }
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(milliseconds: 250), (_) => _tick());
  }

  void _stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  void _closeEngine() {
    if (_engine != nullptr) {
      OpenStemsLib.load().close(_engine);
      _engine = nullptr;
    }
  }

  void _tick() {
    if (_engine == nullptr) return;
    final lib = OpenStemsLib.load();
    // os_separate_to_wav pone cancel=false al empezar: se repite hasta que termine.
    if (_cancelRequested) lib.cancel(_engine);
    _emit(_state.copyWith(progress: lib.progress(_engine)));
  }

  void _finish(Map<String, Object?> m) {
    _stopPolling();
    _closeEngine();
    final code = m['code'] as int?;
    final error = m['error'] as String?;
    if (code == OsResult.ok) {
      // Con Completo, la 2.ª pasada puede no haber terminado: la canción queda con 4 pistas.
      final refine = m['refine'] as int?;
      String? note;
      if (_state.refineOnly && refine != OsResult.ok) {
        // Nada cambió: la canción sigue con 4 pistas.
        if (refine == OsResult.cancelled || _cancelRequested) {
          _emit(const JobState(JobPhase.cancelled, refineOnly: true));
        } else {
          _emit(
            JobState(
              JobPhase.failed,
              refineOnly: true,
              error: tr(
                'Sigue con 4 pistas: ${m['refineError'] ?? tr('error desconocido', 'unknown error')}',
                'Keeping 4 stems: ${m['refineError'] ?? tr('error desconocido', 'unknown error')}',
              ),
            ),
          );
        }
        _states.close();
        return;
      }
      if (_state.twoPasses && refine != OsResult.ok) {
        note = refine == OsResult.cancelled || _cancelRequested
            ? tr(
                'Se quedó con 4 pistas: cancelaste la guitarra y el piano',
                'Kept 4 stems: you cancelled guitar and piano',
              )
            : tr(
                'Se quedó con 4 pistas: no se pudieron sacar la guitarra y el '
                    'piano (${m['refineError'] ?? tr('error desconocido', 'unknown error')})',
                'Kept 4 stems: guitar and piano couldn\'t be extracted (${m['refineError'] ?? tr('error desconocido', 'unknown error')})',
              );
      }
      _emit(_state.copyWith(phase: JobPhase.done, progress: 1, note: note));
    } else if (code == OsResult.cancelled ||
        (_cancelRequested && error == null)) {
      _emit(const JobState(JobPhase.cancelled));
    } else {
      _emit(
        JobState(
          JobPhase.failed,
          error:
              error ?? tr('error desconocido ($code)', 'unknown error ($code)'),
        ),
      );
    }
    _states.close();
  }

  void _emit(JobState s) {
    _state = s;
    if (!_states.isClosed) _states.add(s);
  }

  /// El Isolate sigue hasta que el motor vea la cancelación; entonces _finish cierra el motor.
  void dispose() => cancel();
}

class _Args {
  _Args(
    this.modelPath,
    this.refineModelPath,
    this.audioPath,
    this.outDir,
    this.threads,
    this.workers,
    this.shifts,
    this.overlap,
  ) : es = spanish;
  final bool es;
  final String outDir;
  final String? modelPath, audioPath; // null = solo la 2.ª pasada
  final String? refineModelPath;
  final int threads, workers, shifts;
  final double overlap;
}

Future<void> _worker((_Args, SendPort) msg) async {
  final (args, out) = msg;
  spanish = args.es;
  final lib = OpenStemsLib.load();
  const errLen = 512;
  final err = calloc<Uint8>(errLen).cast<Utf8>();
  final dir = args.outDir.toNativeUtf8();
  if (args.modelPath == null || args.audioPath == null) {
    try {
      _refinePass(lib, args, dir, err, errLen, out);
    } catch (e) {
      out.send({'type': 'result', 'error': '$e'});
    } finally {
      calloc.free(err);
      calloc.free(dir);
    }
    return;
  }
  final model = args.modelPath!.toNativeUtf8();
  final path = args.audioPath!.toNativeUtf8();
  try {
    final engine = lib.open(model, args.threads, args.workers, err, errLen);
    if (engine == nullptr) {
      out.send({
        'type': 'result',
        'error': tr(
          'no se pudo cargar el modelo: ${err.toDartString()}',
          'couldn\'t load the model: ${err.toDartString()}',
        ),
      });
      return;
    }
    lib.setQuality(engine, args.shifts, args.overlap);
    out.send({'type': 'engine', 'address': engine.address});
    final audio = lib.audioLoad(path, err, errLen);
    if (audio == nullptr) {
      out.send({
        'type': 'result',
        'error': tr(
          'no se pudo leer la canción: ${err.toDartString()}',
          'couldn\'t read the song: ${err.toDartString()}',
        ),
      });
      return;
    }
    final int code;
    try {
      final frames = lib.audioLength(audio);
      out.send({
        'type': 'separating',
        'seconds': frames / 44100.0,
        'rate': lib.audioSourceRate(audio),
      });
      code = lib.separateToWav(engine, lib.audioData(audio), frames, dir);
    } finally {
      lib.audioFree(
        audio,
      ); // antes de la 2.ª pasada: libera la canción decodificada
    }
    final refinePath = args.refineModelPath;
    if (code != OsResult.ok || refinePath == null) {
      final e = code < 0 ? lib.lastError(engine).toDartString() : null;
      out.send({'type': 'result', 'code': code, 'error': e});
      return;
    }
    // 2.ª pasada. El hilo principal cierra el motor de 4 pistas (no se vuelve a tocar aquí) y
    // contesta si sigue (false = se pidió cancelar justo al acabar la 1.ª).
    final ack = ReceivePort();
    out.send({'type': 'firstPassDone', 'ack': ack.sendPort});
    final go = await ack.first as bool;
    if (!go) {
      out.send({
        'type': 'result',
        'code': OsResult.ok,
        'refine': OsResult.cancelled,
      });
      return;
    }
    _refinePass(lib, args, dir, err, errLen, out);
  } catch (e) {
    out.send({'type': 'result', 'error': '$e'});
  } finally {
    calloc.free(err);
    calloc.free(model);
    calloc.free(path);
    calloc.free(dir);
  }
}

/// 2.ª pasada: abre el modelo de 6 pistas y saca guitarra y piano de other.wav.
void _refinePass(
  OpenStemsLib lib,
  _Args args,
  Pointer<Utf8> dir,
  Pointer<Utf8> err,
  int errLen,
  SendPort out,
) {
  final model6 = args.refineModelPath!.toNativeUtf8();
  final Pointer<OsEngine> e6;
  try {
    e6 = lib.open(model6, args.threads, args.workers, err, errLen);
  } finally {
    calloc.free(model6);
  }
  if (e6 == nullptr) {
    out.send({
      'type': 'result',
      'code': OsResult.ok,
      'refine': -1,
      'refineError': tr(
        'no se pudo cargar el modelo: ${err.toDartString()}',
        'couldn\'t load the model: ${err.toDartString()}',
      ),
    });
    return;
  }
  out.send({'type': 'refineEngine', 'address': e6.address});
  final rc = lib.refineOther(e6, dir);
  out.send({
    'type': 'result',
    'code': OsResult.ok,
    'refine': rc,
    'refineError': rc < 0 ? lib.lastError(e6).toDartString() : null,
  });
}
