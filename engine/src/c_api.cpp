#include "openstems/openstems_c.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <exception>
#include <memory>
#include <string>
#include <vector>

#include "openstems/audio.h"
#include "openstems/separator.h"

using namespace openstems;

struct os_audio {
  Audio44k a;
};

struct os_engine {
  std::unique_ptr<Separator> sep;
  std::atomic<double> progress{0.0};
  std::atomic<bool> cancel{false};
  std::string error;
};

namespace {

// Orden de las salidas de htdemucs / htdemucs_6s (model.sources).
const char* const kNames[kMaxSources] = {"drums", "bass", "other", "vocals", "guitar", "piano"};

void put_u32(unsigned char* p, uint32_t v) {
  for (int i = 0; i < 4; ++i) p[i] = static_cast<unsigned char>(v >> (8 * i));
}
void put_u16(unsigned char* p, uint16_t v) {
  p[0] = static_cast<unsigned char>(v);
  p[1] = static_cast<unsigned char>(v >> 8);
}

// Cabecera WAV PCM 16 bits estéreo de 44 bytes.
void wav_header(unsigned char h[44], uint32_t frames) {
  const uint32_t data = frames * kChannels * 2;
  std::memcpy(h, "RIFF", 4);
  put_u32(h + 4, 36 + data);
  std::memcpy(h + 8, "WAVEfmt ", 8);
  put_u32(h + 16, 16);
  put_u16(h + 20, 1);  // PCM
  put_u16(h + 22, kChannels);
  put_u32(h + 24, kSampleRate);
  put_u32(h + 28, kSampleRate * kChannels * 2);
  put_u16(h + 32, kChannels * 2);
  put_u16(h + 34, 16);
  std::memcpy(h + 36, "data", 4);
  put_u32(h + 40, data);
}

struct WavSet {
  int n = 0;
  std::FILE* f[kMaxSources] = {};
  std::string path[kMaxSources];
  std::vector<int16_t> buf;

  // Un WAV por nombre: <dir>/<names[s]>.wav.
  bool open(const std::string& dir, uint32_t frames, const char* const* names, int count) {
    n = count;
    unsigned char h[44];
    wav_header(h, frames);
    for (int s = 0; s < n; ++s) {
      path[s] = dir + "/" + names[s] + ".wav";
      f[s] = std::fopen(path[s].c_str(), "wb");
      if (!f[s] || std::fwrite(h, 1, 44, f[s]) != 44) return false;
    }
    return true;
  }
  bool write(const float* block, int count) {
    buf.resize(std::size_t(count) * kChannels);
    for (int s = 0; s < n; ++s) {
      const float* l = block + std::size_t(s * kChannels) * count;
      const float* r = l + count;
      for (int i = 0; i < count; ++i) {
        buf[2 * i] = to_i16(l[i]);
        buf[2 * i + 1] = to_i16(r[i]);
      }
      if (std::fwrite(buf.data(), sizeof(int16_t), buf.size(), f[s]) != buf.size()) return false;
    }
    return true;
  }
  bool close() {
    bool ok = true;
    for (auto& x : f)
      if (x) {
        ok &= std::fclose(x) == 0;
        x = nullptr;
      }
    return ok;
  }
  void remove_all() {
    close();
    for (auto& p : path)
      if (!p.empty()) std::remove(p.c_str());
  }
  static int16_t to_i16(float v) {
    const float x = std::clamp(v, -1.0f, 1.0f) * 32767.0f;
    return static_cast<int16_t>(std::lrint(x));
  }
};

void copy_err(char* err, int len, const std::string& msg) {
  if (!err || len <= 0) return;
  const std::size_t n = std::min<std::size_t>(msg.size(), std::size_t(len - 1));
  std::memcpy(err, msg.data(), n);
  err[n] = '\0';
}

}  // namespace

extern "C" {

const char* os_version(void) { return "open-stems engine 0.1 (HTDemucs, ONNX Runtime 1.32)"; }

os_engine* os_open(const char* model_path, int threads, char* err, int err_len) {
  return os_open_ex(model_path, threads, 1, err, err_len);
}

os_engine* os_open_ex(const char* model_path, int threads, int workers, char* err, int err_len) {
  if (!model_path) {
    copy_err(err, err_len, "model_path es NULL");
    return nullptr;
  }
  try {
    auto e = std::make_unique<os_engine>();
    e->sep = std::make_unique<Separator>(model_path, threads, workers);
    copy_err(err, err_len, "");
    return e.release();
  } catch (const std::exception& ex) {
    copy_err(err, err_len, ex.what());
  } catch (...) {
    copy_err(err, err_len, "error desconocido");
  }
  return nullptr;
}

void os_set_quality(os_engine* e, int shifts, float overlap) {
  if (e) e->sep->set_quality(shifts, overlap);
}

int os_separate_to_wav(os_engine* e, const float* mix, int64_t length, const char* out_dir) {
  if (!e) return OS_ERR_ARGS;
  e->error.clear();
  e->progress = 0.0;
  e->cancel = false;
  // El WAV guarda el tamaño en 32 bits: hasta ~3,3 h estéreo de 16 bits.
  if (!mix || !out_dir || length <= 0 || length > (int64_t{1} << 30) / kChannels) {
    e->error = "argumentos no válidos";
    return OS_ERR_ARGS;
  }
  WavSet wav;
  if (!wav.open(out_dir, static_cast<uint32_t>(length), kNames, e->sep->sources())) {
    wav.remove_all();
    e->error = std::string("no se pudo crear los WAV en ") + out_dir;
    return OS_ERR_IO;
  }
  bool io_ok = true;
  try {
    const bool done = e->sep->separate_track(
        mix, length,
        [&](const float* block, int64_t, int count) { io_ok = io_ok && wav.write(block, count); },
        [&](double p) {
          e->progress = p;
          return io_ok && !e->cancel.load();
        });
    if (!io_ok || !wav.close()) {
      wav.remove_all();
      e->error = "error al escribir los WAV";
      return OS_ERR_IO;
    }
    if (!done) {
      wav.remove_all();
      return OS_CANCELLED;
    }
  } catch (const std::exception& ex) {
    wav.remove_all();
    e->error = ex.what();
    return OS_ERR_RUN;
  }
  return OS_OK;
}

int os_engine_sources(const os_engine* e) { return e ? e->sep->sources() : 0; }

int os_refine_other(os_engine* e, const char* stems_dir) {
  if (!e) return OS_ERR_ARGS;
  e->error.clear();
  e->progress = 0.0;
  e->cancel = false;
  if (!stems_dir || e->sep->sources() != 6) {
    e->error = "hace falta el modelo de 6 pistas";
    return OS_ERR_ARGS;
  }
  const std::string dir = stems_dir;
  const std::string other_path = dir + "/other.wav";
  Audio44k other;
  std::string msg;
  if (!load_audio(other_path, other, msg)) {
    e->error = "no se pudo leer other.wav: " + msg;
    return OS_ERR_IO;
  }
  const int64_t length = other.frames;
  // guitar.wav, piano.wav y el resto en other.tmp.wav; other.wav no se toca hasta el final,
  // así que cancelar o fallar deja la separación de 4 pistas intacta.
  static const char* const kOut[3] = {"guitar", "piano", "other.tmp"};
  WavSet wav;
  if (!wav.open(dir, static_cast<uint32_t>(length), kOut, 3)) {
    wav.remove_all();
    e->error = "no se pudo crear los WAV en " + dir;
    return OS_ERR_IO;
  }
  bool io_ok = true;
  std::vector<float> block3;
  try {
    const float* in = other.planar.data();
    const bool done = e->sep->separate_track(
        in, length,
        [&](const float* block, int64_t offset, int count) {
          // block [6][2][count]: guitar = 4, piano = 5; el resto = other - guitar - piano, así
          // la suma de las pistas sigue siendo la canción.
          const std::size_t cc = std::size_t(kChannels) * count;
          block3.resize(3 * cc);
          const float* g = block + 4 * cc;
          const float* p = block + 5 * cc;
          std::copy(g, g + cc, block3.data());
          std::copy(p, p + cc, block3.data() + cc);
          for (int c = 0; c < kChannels; ++c)
            for (int i = 0; i < count; ++i) {
              const std::size_t k = std::size_t(c) * count + i;
              block3[2 * cc + k] = in[c * length + offset + i] - g[k] - p[k];
            }
          io_ok = io_ok && wav.write(block3.data(), count);
        },
        [&](double pr) {
          e->progress = pr;
          return io_ok && !e->cancel.load();
        });
    if (!io_ok || !wav.close()) {
      wav.remove_all();
      e->error = "error al escribir los WAV";
      return OS_ERR_IO;
    }
    if (!done) {
      wav.remove_all();
      return OS_CANCELLED;
    }
  } catch (const std::exception& ex) {
    wav.remove_all();
    e->error = ex.what();
    return OS_ERR_RUN;
  }
  if (std::rename(wav.path[2].c_str(), other_path.c_str()) != 0) {
    wav.remove_all();
    e->error = "no se pudo sustituir other.wav";
    return OS_ERR_IO;
  }
  return OS_OK;
}

double os_progress(const os_engine* e) { return e ? e->progress.load() : 0.0; }
void os_cancel(os_engine* e) {
  if (e) e->cancel = true;
}
const char* os_last_error(const os_engine* e) { return e ? e->error.c_str() : ""; }
void os_close(os_engine* e) { delete e; }

os_audio* os_audio_load(const char* path, char* err, int err_len) {
  if (!path) {
    copy_err(err, err_len, "path es NULL");
    return nullptr;
  }
  try {
    auto a = std::make_unique<os_audio>();
    std::string msg;
    if (!load_audio(path, a->a, msg)) {
      copy_err(err, err_len, msg);
      return nullptr;
    }
    copy_err(err, err_len, "");
    return a.release();
  } catch (const std::bad_alloc&) {
    copy_err(err, err_len, "no hay memoria suficiente para cargar la canción");
  } catch (const std::exception& ex) {
    copy_err(err, err_len, ex.what());
  }
  return nullptr;
}
const float* os_audio_data(const os_audio* a) { return a ? a->a.planar.data() : nullptr; }
int64_t os_audio_length(const os_audio* a) { return a ? a->a.frames : 0; }
int os_audio_source_rate(const os_audio* a) { return a ? a->a.source_rate : 0; }
int os_audio_source_channels(const os_audio* a) { return a ? a->a.source_channels : 0; }
void os_audio_free(os_audio* a) { delete a; }

}  // extern "C"
