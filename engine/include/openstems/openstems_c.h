/* API C del motor de open-stems, pensada para el FFI de Flutter (dart:ffi).
 *
 * Flujo:  os_open -> os_separate_to_wav (bloquea; lanzarla en un Isolate aparte)
 *         mientras tanto, desde otro hilo: os_progress / os_cancel
 *         os_close
 *
 * Sin callbacks: Dart solo puede recibir callbacks de otros hilos de forma asíncrona,
 * y los punteros que se le pasaran ya no serían válidos. El progreso se consulta.
 *
 * Audio de entrada: float32 planar [2][length] a 44100 Hz. os_audio_load lo prepara desde un
 * archivo (decodifica, pasa a estéreo y remuestrea); os_audio_data va directo a os_separate_to_wav.
 * Salida: drums.wav, bass.wav, other.wav, vocals.wav (PCM 16 bits estéreo, 44100 Hz).
 */
#ifndef OPENSTEMS_C_H
#define OPENSTEMS_C_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__GNUC__)
#define OS_API __attribute__((visibility("default")))
#else
#define OS_API
#endif

typedef struct os_engine os_engine;

enum {
  OS_OK = 0,
  OS_CANCELLED = 1,
  OS_ERR_ARGS = -1,
  OS_ERR_MODEL = -2,  /* no se pudo cargar el modelo */
  OS_ERR_RUN = -3,    /* fallo de ONNX Runtime al separar */
  OS_ERR_IO = -4,     /* no se pudo escribir algún WAV */
  OS_ERR_AUDIO = -5,  /* no se pudo abrir o arrancar la salida de audio */
};

OS_API const char* os_version(void);

/* threads <= 0: los que elija ONNX Runtime. Devuelve NULL si falla; el motivo queda en
 * err (si no es NULL), terminado en '\0'. */
OS_API os_engine* os_open(const char* model_path, int threads, char* err, int err_len);
/* Igual, con 'workers' sesiones que separan trozos a la vez (threads hilos cada una; resultado
 * idéntico; cada sesión ocupa ~650 MB). os_open = os_open_ex con workers = 1. */
OS_API os_engine* os_open_ex(const char* model_path, int threads, int workers, char* err,
                             int err_len);

/* Separa y escribe <out_dir>/<fuente>.wav. Devuelve OS_OK, OS_CANCELLED o un OS_ERR_*.
 * Si se cancela o falla, los WAV a medias se borran. */
OS_API int os_separate_to_wav(os_engine* e, const float* mix, int64_t length, const char* out_dir);

/* Calidad de las siguientes separaciones. shifts >= 2: separa la canción ese número de veces,
 * desplazada en pasos fijos de hasta 0,5 s, y promedia (×shifts tiempo; guarda las fuentes de la
 * canción entera, ~85 MB por minuto). overlap: solape entre trozos, 0..0,9 (0,25 por defecto;
 * 0,5 ≈ ×1,5 tiempo). Llamar antes de os_separate_to_wav, no durante. */
OS_API void os_set_quality(os_engine* e, int shifts, float overlap);

/* Fuentes del modelo abierto: 4 (htdemucs) o 6 (htdemucs_6s). os_separate_to_wav escribe
 * drums, bass, other, vocals y, con 6, también guitar y piano. */
OS_API int os_engine_sources(const os_engine* e);

/* Cascada para 6 pistas: con el modelo de 6 pistas, separa <stems_dir>/other.wav (de una
 * separación de 4 pistas) y escribe guitar.wav y piano.wav; other.wav pasa a ser
 * other - guitar - piano. Bloquea como os_separate_to_wav (progreso y cancelación iguales).
 * Si se cancela o falla, other.wav queda como estaba y no quedan guitar/piano a medias. */
OS_API int os_refine_other(os_engine* e, const char* stems_dir);

/* Seguras desde cualquier hilo mientras os_separate_to_wav está en marcha. */
OS_API double os_progress(const os_engine* e); /* 0..1 */
OS_API void os_cancel(os_engine* e);

/* Último error de os_separate_to_wav ("" si no hubo). Válido hasta la siguiente llamada. */
OS_API const char* os_last_error(const os_engine* e);

OS_API void os_close(os_engine* e);

/* ---- Carga de audio ----
 * Decodifica el archivo (Android: lo que soporte MediaCodec: mp3, m4a/aac, flac, ogg, opus, wav...;
 * escritorio: solo WAV), lo pasa a estéreo como demucs (mono -> se repite, >2 canales -> los 2
 * primeros) y lo remuestrea a 44100 Hz. Bloquea (1-3 s por canción): llamar desde un Isolate.
 * Devuelve NULL si falla; el motivo queda en err (si no es NULL). Máximo 20 minutos. */
typedef struct os_audio os_audio;

OS_API os_audio* os_audio_load(const char* path, char* err, int err_len);
OS_API const float* os_audio_data(const os_audio* a);   /* planar [2][length], 44100 Hz */
OS_API int64_t os_audio_length(const os_audio* a);      /* muestras por canal */
OS_API int os_audio_source_rate(const os_audio* a);     /* Hz del archivo original */
OS_API int os_audio_source_channels(const os_audio* a);
OS_API void os_audio_free(os_audio* a);

/* ---- Reproductor / mezclador de las 4 pistas ----
 * Abre <stems_dir>/{drums,bass,other,vocals}.wav (lo que escribe os_separate_to_wav) o, si existe
 * track01.wav, la secuencia track01..NN.
 * Todas las funciones vuelven enseguida y valen desde el hilo de la UI. Posiciones en muestras
 * a 44100 Hz. Pistas: 0 drums, 1 bass, 2 other, 3 vocals. Salida: AAudio (solo Android). */
typedef struct os_player os_player;

OS_API os_player* os_player_open(const char* stems_dir, char* err, int err_len);
OS_API int64_t os_player_length(const os_player* p);
OS_API int os_player_stems(const os_player* p); /* 4, 6 con guitar.wav y piano.wav, o 1..32 con track01.wav… */
OS_API int os_player_play(os_player* p); /* OS_OK u OS_ERR_AUDIO (motivo en os_player_error) */
OS_API void os_player_pause(os_player* p);
OS_API int os_player_is_playing(const os_player* p); /* 0 al llegar al final o si se desconecta la salida */
OS_API void os_player_seek(os_player* p, int64_t frame);
OS_API int64_t os_player_position(const os_player* p);
OS_API void os_player_set_gain(os_player* p, int stem, float gain); /* 0..2 (1 = original) */
OS_API void os_player_set_loop(os_player* p, int64_t start, int64_t end); /* end <= start: sin bucle */
OS_API float os_player_level(os_player* p, int stem); /* pico desde la última lectura */
/* Forma de onda: pico (0..1) de n bloques iguales de la pista. Tarda (lee el WAV entero):
 * llamar fuera del hilo de la UI y no cerrar el reproductor mientras tanto. OS_OK u OS_ERR_ARGS. */
OS_API int os_player_waveform(const os_player* p, int stem, float* out, int n);
/* Tempo y tono (SoundTouch); con 1 y 0 el sonido es el original, sin procesar. */
OS_API void os_player_set_tempo(os_player* p, float tempo);      /* 0,5..1,5 (1 = original) */
OS_API void os_player_set_pitch(os_player* p, float semitones);  /* -12..12 */
/* Metrónomo: clics en los pulsos (segundos, n valores; accent[i] != 0 = primer pulso del compás, puede ser
 * NULL). Se copian; n = 0 los quita. El clic no cambia con el tono y sigue a la velocidad. */
OS_API void os_player_set_clicks(os_player* p, const double* seconds, const uint8_t* accent, int n);
OS_API void os_player_set_click_gain(os_player* p, float gain); /* 0 = apagado, 1 = normal, hasta 2 */
/* Salida dividida (directo): pistas en mono a izquierda y derecha por separado; el clic, solo a la izquierda. */
OS_API void os_player_set_split(os_player* p, int on);
OS_API void os_player_set_split_gain(os_player* p, int stem, float left, float right); /* 0..2 */
OS_API const char* os_player_error(const os_player* p);
OS_API void os_player_close(os_player* p);

/* ---- Exportar la mezcla ----
 * Escribe en out_wav (PCM 16 bits estéreo 44,1 kHz) la canción entera de <stems_dir> con una ganancia
 * por pista (0..2; n = número de pistas (os_player_stems), en el orden del reproductor) y con la velocidad y el
 * tono dados, sin bucle ni metrónomo. Lo que pase de [-1,1] se recorta. Usa un mezclador propio (no
 * toca el que suene). Bloquea: llamar desde un Isolate. Si falla no deja el archivo a medias.
 * Devuelve OS_OK, OS_ERR_ARGS u OS_ERR_IO (motivo en err). */
OS_API int os_mix_export(const char* stems_dir, const float* gains, int n, float tempo,
                         float pitch, const char* out_wav, char* err, int err_len);

/* ---- Acordes (Chordino, GPL-2.0+) ----
 * Lee <stems_dir>/bass.wav y other.wav (la armonía sin voz ni batería), los suma en mono y escribe
 * json_path (p. ej. <stems_dir>/chords.json):
 *   {"version":1,"length":S,"chords":[{"t":0.00,"label":"Dm","notes":[50,53,57]},...]}
 * Cada acorde dura hasta el siguiente; "N" = sin acorde (notes vacío). Bloquea (unos 4 s por
 * canción de 4 min en gama alta): llamar desde un Isolate. progress (puede ser NULL) va de 0 a 1
 * y se puede leer desde otro hilo. Devuelve OS_OK, OS_ERR_ARGS, OS_ERR_IO (motivo en err). */
OS_API int os_chords_detect(const char* stems_dir, const char* json_path, float* progress,
                            char* err, int err_len);

/* ---- Pulsos (Beat This!, MIT) ----
 * Suma en mono las pistas que haya en <stems_dir> (vocals, drums, bass, other .wav), la pasa a
 * 22 050 Hz y escribe json_path (p. ej. <stems_dir>/beats.json):
 *   {"version":1,"length":S,"bpm":B,"beats":[0.42,0.72,...],"downbeats":[0.42,1.62,...]}
 * Tiempos en segundos; cada tiempo fuerte coincide con un pulso; bpm = 60 / mediana entre pulsos.
 * model_path: beat_this_final0_fp16w.ort. threads <= 0: los que decida ONNX Runtime. Bloquea
 * (unos 8 s por canción de 3,5 min en gama alta): llamar desde un Isolate. progress (puede ser
 * NULL) va de 0 a 1. Devuelve OS_OK, OS_ERR_ARGS, OS_ERR_IO, OS_ERR_MODEL u OS_ERR_RUN. */
OS_API int os_beats_detect(const char* stems_dir, const char* model_path, const char* json_path,
                           int threads, float* progress, char* err, int err_len);

/* ---- Letra (whisper.cpp, MIT; modelos Whisper de OpenAI, MIT) ----
 * Lee <stems_dir>/vocals.wav, la pasa a mono 16 kHz, la transcribe y escribe json_path
 * (p. ej. <stems_dir>/lyrics.json):
 *   {"version":1,"language":"es","length":S,"lines":[
 *     {"t":9.70,"end":17.00,"text":"Frente a Jericó…","words":[[9.70,"Frente"],[10.02,"a"],…]},…]}
 * Una línea = un segmento de Whisper; t = su primera palabra. Tiempos de palabra por DTW (las cabezas
 * de alineación se eligen leyendo el encabezado del modelo). Se descartan los segmentos sin voz real
 * (Whisper inventa frases en los silencios). model_path: ggml-*.bin (p. ej. ggml-small-q5_1.bin).
 * language: "es", "en"… o "auto"/NULL para detectarlo. threads <= 0: 4. Bloquea (medio minuto o más
 * por canción): llamar desde un Isolate. progress (puede ser NULL) va de 0 a 1.
 * Devuelve OS_OK, OS_ERR_ARGS, OS_ERR_IO, OS_ERR_MODEL u OS_ERR_RUN. */
OS_API int os_lyrics_transcribe(const char* stems_dir, const char* model_path,
                                const char* json_path, const char* language, int threads,
                                float* progress, char* err, int err_len);

#ifdef __cplusplus
}
#endif

#endif /* OPENSTEMS_C_H */
