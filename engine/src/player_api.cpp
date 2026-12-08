// API C del reproductor: Mixer + salida AAudio (NDK, API 26+; sin dependencias externas).
// En escritorio no hay salida: se abre y se controla (para pruebas), pero play() falla.

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "openstems/mixer.h"
#include "openstems/openstems_c.h"

#ifdef __ANDROID__
#include <aaudio/AAudio.h>
#endif

using openstems::Mixer;

struct os_player {
  Mixer mix;
  std::mutex mu;  // protege stream y error (nunca se toma en el hilo de audio)
  std::string error;
#ifdef __ANDROID__
  AAudioStream* stream = nullptr;
  std::thread restarter;
  std::atomic<bool> restarting{false};
  std::atomic<bool> closing{false};
#endif
};

namespace {

void copy_err(char* err, int len, const std::string& msg) {
  if (!err || len <= 0) return;
  const std::size_t n = std::min<std::size_t>(msg.size(), std::size_t(len - 1));
  std::memcpy(err, msg.data(), n);
  err[n] = '\0';
}

#ifdef __ANDROID__
aaudio_data_callback_result_t on_data(AAudioStream*, void* user, void* audio, int32_t frames) {
  static_cast<os_player*>(user)->mix.render(static_cast<float*>(audio), frames);
  return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

void on_error(AAudioStream*, void* user, aaudio_result_t err);

// Con p->mu tomado.
void close_stream(os_player* p) {
  if (!p->stream) return;
  AAudioStream_requestStop(p->stream);
  AAudioStream_close(p->stream);
  p->stream = nullptr;
}

// Con p->mu tomado.
bool open_stream(os_player* p) {
  if (p->stream) return true;
  AAudioStreamBuilder* b = nullptr;
  if (AAudio_createStreamBuilder(&b) != AAUDIO_OK) {
    p->error = "AAudio no disponible";
    return false;
  }
  AAudioStreamBuilder_setDirection(b, AAUDIO_DIRECTION_OUTPUT);
  AAudioStreamBuilder_setFormat(b, AAUDIO_FORMAT_PCM_FLOAT);
  AAudioStreamBuilder_setChannelCount(b, 2);
  AAudioStreamBuilder_setSampleRate(b, Mixer::kRate);  // si el equipo va a 48 kHz, AAudio convierte
  AAudioStreamBuilder_setSharingMode(b, AAUDIO_SHARING_MODE_SHARED);
  AAudioStreamBuilder_setDataCallback(b, on_data, p);
  AAudioStreamBuilder_setErrorCallback(b, on_error, p);
  const aaudio_result_t r = AAudioStreamBuilder_openStream(b, &p->stream);
  AAudioStreamBuilder_delete(b);
  if (r != AAUDIO_OK || !p->stream) {
    p->stream = nullptr;
    p->error = std::string("no se pudo abrir la salida de audio: ") + AAudio_convertResultToText(r);
    return false;
  }
  if (AAudioStream_getSampleRate(p->stream) != Mixer::kRate) {
    p->error = "la salida de audio no acepta 44100 Hz";
    close_stream(p);
    return false;
  }
  return true;
}

// Se desconecta la salida (p. ej. se quitan los auriculares): se pausa, como hace cualquier
// reproductor, y se prepara una salida nueva en otro hilo (no se puede hacer desde aquí).
void on_error(AAudioStream*, void* user, aaudio_result_t err) {
  auto* p = static_cast<os_player*>(user);
  p->mix.stop_now();
  if (err != AAUDIO_ERROR_DISCONNECTED || p->closing || p->restarting.exchange(true)) return;
  if (p->restarter.joinable()) p->restarter.detach();  // el anterior ya terminó (restarting era false)
  p->restarter = std::thread([p] {
    std::lock_guard<std::mutex> l(p->mu);
    close_stream(p);
    if (!p->closing) open_stream(p);
    p->restarting = false;
  });
}
#endif

}  // namespace

extern "C" {

os_player* os_player_open(const char* stems_dir, char* err, int err_len) {
  if (!stems_dir) {
    copy_err(err, err_len, "stems_dir es NULL");
    return nullptr;
  }
  auto p = std::make_unique<os_player>();
  std::string msg;
  if (!p->mix.open(stems_dir, msg)) {
    copy_err(err, err_len, msg);
    return nullptr;
  }
  copy_err(err, err_len, "");
  return p.release();
}

int64_t os_player_length(const os_player* p) { return p ? p->mix.length() : 0; }
int os_player_stems(const os_player* p) { return p ? p->mix.stems() : 0; }

int os_player_play(os_player* p) {
  if (!p) return OS_ERR_ARGS;
#ifdef __ANDROID__
  std::lock_guard<std::mutex> l(p->mu);
  if (!open_stream(p)) return OS_ERR_AUDIO;
  p->mix.play();
  const aaudio_result_t r = AAudioStream_requestStart(p->stream);
  if (r != AAUDIO_OK) {
    p->mix.stop_now();
    p->error = std::string("no se pudo arrancar el audio: ") + AAudio_convertResultToText(r);
    return OS_ERR_AUDIO;
  }
  p->error.clear();
  return OS_OK;
#else
  std::lock_guard<std::mutex> l(p->mu);
  p->error = "sin salida de audio en escritorio";
  return OS_ERR_AUDIO;
#endif
}

void os_player_pause(os_player* p) {
  if (!p) return;
  p->mix.pause();
#ifdef __ANDROID__
  // Espera a que la rampa de 10 ms termine (como mucho 100 ms) y para la salida (ahorra batería).
  for (int i = 0; i < 20 && !p->mix.stopped(); ++i) std::this_thread::sleep_for(std::chrono::milliseconds(5));
  p->mix.stop_now();
  std::lock_guard<std::mutex> l(p->mu);
  if (p->stream) AAudioStream_requestPause(p->stream);
#endif
}

int os_player_is_playing(const os_player* p) { return p && p->mix.playing() ? 1 : 0; }
void os_player_seek(os_player* p, int64_t frame) {
  if (p) p->mix.seek(frame);
}
#ifdef __ANDROID__
namespace {
// Muestras entregadas a AAudio que aún no han salido por el altavoz.
int64_t output_latency(os_player* p) {
  std::lock_guard<std::mutex> l(p->mu);
  if (!p->stream || AAudioStream_getState(p->stream) != AAUDIO_STREAM_STATE_STARTED) return 0;
  const int64_t written = AAudioStream_getFramesWritten(p->stream);
  int64_t frame = 0, ns = 0;
  int64_t lat;
  if (AAudioStream_getTimestamp(p->stream, CLOCK_MONOTONIC, &frame, &ns) == AAUDIO_OK) {
    timespec now{};
    clock_gettime(CLOCK_MONOTONIC, &now);
    const int64_t elapsed = int64_t(now.tv_sec) * 1000000000LL + now.tv_nsec - ns;
    lat = written - (frame + elapsed * Mixer::kRate / 1000000000LL);
  } else {
    lat = written - AAudioStream_getFramesRead(p->stream);  // sin marca de tiempo: solo el búfer
  }
  return std::clamp<int64_t>(lat, 0, Mixer::kRate);  // como mucho 1 s (Bluetooth)
}
}  // namespace
#endif

int64_t os_player_position(const os_player* p) {
  if (!p) return 0;
#ifdef __ANDROID__
  // Lo que suena, no lo que se ha mezclado: la pantalla (metrónomo visual, letra, acordes) va con el oído.
  if (p->mix.playing()) return p->mix.position_behind(output_latency(const_cast<os_player*>(p)));
#endif
  return p->mix.position();
}
void os_player_set_gain(os_player* p, int stem, float gain) {
  if (p) p->mix.set_gain(stem, gain);
}
void os_player_set_loop(os_player* p, int64_t start, int64_t end) {
  if (p) p->mix.set_loop(start, end);
}
void os_player_set_tempo(os_player* p, float tempo) {
  if (p) p->mix.set_tempo(tempo);
}
void os_player_set_pitch(os_player* p, float semitones) {
  if (p) p->mix.set_pitch(semitones);
}
void os_player_set_clicks(os_player* p, const double* seconds, const uint8_t* accent, int n) {
  if (p) p->mix.set_clicks(seconds, accent, n);
}
void os_player_set_click_gain(os_player* p, float gain) {
  if (p) p->mix.set_click_gain(gain);
}
void os_player_set_split(os_player* p, int on) {
  if (p) p->mix.set_split(on != 0);
}
void os_player_set_split_gain(os_player* p, int stem, float left, float right) {
  if (p) p->mix.set_split_gain(stem, left, right);
}
float os_player_level(os_player* p, int stem) { return p ? p->mix.take_level(stem) : 0.0f; }
int os_player_waveform(const os_player* p, int stem, float* out, int n) {
  return p && p->mix.waveform(stem, out, n) ? OS_OK : OS_ERR_ARGS;
}

const char* os_player_error(const os_player* p) {
  // Solo se escribe con mu tomado desde play/reinicio; la UI lo lee tras un fallo de play.
  return p ? p->error.c_str() : "";
}

void os_player_close(os_player* p) {
  if (!p) return;
#ifdef __ANDROID__
  p->closing = true;
  {
    std::lock_guard<std::mutex> l(p->mu);
    close_stream(p);  // tras esto no hay más callbacks
  }
  if (p->restarter.joinable()) p->restarter.join();
  {
    std::lock_guard<std::mutex> l(p->mu);
    close_stream(p);  // por si el reinicio abrió una justo antes
  }
#endif
  delete p;
}

int os_mix_export(const char* stems_dir, const float* gains, int n, float tempo, float pitch,
                  const char* out_wav, char* err, int err_len) {
  if (!stems_dir || !gains || !out_wav) {
    copy_err(err, err_len, "faltan argumentos");
    return OS_ERR_ARGS;
  }
  Mixer mix;
  std::string msg;
  if (!mix.open(stems_dir, msg)) {
    copy_err(err, err_len, msg);
    return OS_ERR_IO;
  }
  if (n != mix.stems()) {
    copy_err(err, err_len, "el número de ganancias no coincide con el de pistas");
    return OS_ERR_ARGS;
  }
  tempo = std::clamp(tempo, Mixer::kMinTempo, Mixer::kMaxTempo);
  for (int s = 0; s < n; ++s) mix.set_gain(s, gains[s]);
  mix.snap_gains();  // si no, una pista muda se colaría durante la rampa inicial
  mix.set_tempo(tempo);
  mix.set_pitch(pitch);
  mix.play();

  std::FILE* f = std::fopen(out_wav, "wb");
  if (!f) {
    copy_err(err, err_len, "no se puede crear el archivo");
    return OS_ERR_IO;
  }
  const int64_t total = std::llround(double(mix.length()) / tempo);
  unsigned char head[44] = {'R', 'I', 'F', 'F', 0, 0, 0, 0, 'W', 'A', 'V', 'E', 'f', 'm', 't', ' '};
  bool ok = std::fwrite(head, 1, sizeof head, f) == sizeof head;  // se completa al final
  constexpr int kBlock = 1024;
  std::vector<float> buf(2 * kBlock);
  std::vector<int16_t> pcm(2 * kBlock);
  int64_t done = 0;
  while (ok && done < total && !mix.stopped()) {
    mix.render(buf.data(), kBlock);
    const std::size_t m = std::size_t(std::min<int64_t>(kBlock, total - done));
    for (std::size_t i = 0; i < 2 * m; ++i)
      pcm[i] = int16_t(std::lround(std::clamp(buf[i] * 32768.0f, -32768.0f, 32767.0f)));
    ok = std::fwrite(pcm.data(), 4, m, f) == m;
    done += int64_t(m);
  }
  // Cabecera con los tamaños reales (Android es little-endian).
  const uint32_t data = uint32_t(done * 4);
  auto put32 = [&](int at, uint32_t v) {
    for (int i = 0; i < 4; ++i) head[at + i] = static_cast<unsigned char>(v >> (8 * i));
  };
  put32(4, 36 + data);
  put32(16, 16);
  head[20] = 1;  // PCM
  head[22] = 2;  // estéreo
  put32(24, Mixer::kRate);
  put32(28, Mixer::kRate * 4);
  head[32] = 4;   // bytes por frame
  head[34] = 16;  // bits
  std::memcpy(head + 36, "data", 4);
  put32(40, data);
  ok = ok && std::fseek(f, 0, SEEK_SET) == 0 && std::fwrite(head, 1, sizeof head, f) == sizeof head;
  ok = (std::fclose(f) == 0) && ok;
  if (!ok) {
    std::remove(out_wav);
    copy_err(err, err_len, "no se pudo escribir el archivo (¿sin espacio?)");
    return OS_ERR_IO;
  }
  copy_err(err, err_len, "");
  return OS_OK;
}

}  // extern "C"
