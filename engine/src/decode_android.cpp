// Decodificador de Android: AMediaExtractor + AMediaCodec del NDK (libmediandk).
// Abre lo que sepa el teléfono (mp3, aac/m4a, flac, ogg/vorbis, opus, wav...).

#include <fcntl.h>
#include <media/NdkMediaCodec.h>
#include <media/NdkMediaExtractor.h>
#include <media/NdkMediaFormat.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>

#include "openstems/audio.h"

namespace openstems {

namespace {

// Las constantes AMEDIAFORMAT_KEY_* de API >= 28 no existen en API 26: se usan los textos.
constexpr const char* kMime = "mime";
constexpr const char* kRate = "sample-rate";
constexpr const char* kChannelsKey = "channel-count";
constexpr const char* kPcmEncoding = "pcm-encoding";
// android.media.AudioFormat.ENCODING_*
constexpr int32_t kPcm16 = 2, kPcm8 = 3, kPcmFloat = 4, kPcm24 = 21, kPcm32 = 22;

constexpr int64_t kTimeoutUs = 10000;
constexpr int kMaxIdle = 500;  // 5 s sin entrada ni salida -> error (nunca colgarse)

struct Guard {
  int fd = -1;
  AMediaExtractor* ex = nullptr;
  AMediaCodec* codec = nullptr;
  bool started = false;
  AMediaFormat* fmt = nullptr;
  ~Guard() {
    if (codec) {
      if (started) AMediaCodec_stop(codec);
      AMediaCodec_delete(codec);
    }
    if (fmt) AMediaFormat_delete(fmt);
    if (ex) AMediaExtractor_delete(ex);
    if (fd >= 0) close(fd);
  }
};

bool append(const uint8_t* p, std::size_t bytes, int32_t enc, std::vector<float>& dst) {
  std::size_t n;
  const std::size_t old = dst.size();
  switch (enc) {
    case kPcm16:
      n = bytes / 2;
      dst.resize(old + n);
      for (std::size_t i = 0; i < n; ++i) {
        int16_t v;
        std::memcpy(&v, p + 2 * i, 2);
        dst[old + i] = v / 32768.0f;
      }
      return true;
    case kPcmFloat:
      n = bytes / 4;
      dst.resize(old + n);
      std::memcpy(dst.data() + old, p, n * 4);
      return true;
    case kPcm8:
      dst.resize(old + bytes);
      for (std::size_t i = 0; i < bytes; ++i) dst[old + i] = (p[i] - 128) / 128.0f;
      return true;
    case kPcm24:
      n = bytes / 3;
      dst.resize(old + n);
      for (std::size_t i = 0; i < n; ++i) {
        const uint8_t* q = p + 3 * i;
        dst[old + i] = int32_t(uint32_t(q[0]) << 8 | uint32_t(q[1]) << 16 | uint32_t(q[2]) << 24) / 2147483648.0f;
      }
      return true;
    case kPcm32:
      n = bytes / 4;
      dst.resize(old + n);
      for (std::size_t i = 0; i < n; ++i) {
        int32_t v;
        std::memcpy(&v, p + 4 * i, 4);
        dst[old + i] = v / 2147483648.0f;
      }
      return true;
    default:
      return false;
  }
}

}  // namespace

bool decode_file(const std::string& path, PcmAudio& out, std::string& err) {
  // Los WAV PCM se leen directamente: más rápido y sin MediaCodec, que en el Xiaomi (HyperOS) se
  // quedó colgado leyendo el other.wav del propio motor en la cascada de 6 pistas.
  {
    std::string wav_err;
    if (decode_wav(path, out, wav_err)) return true;
    out.interleaved.clear();
  }
  Guard g;
  g.fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
  struct stat st {};
  if (g.fd < 0 || fstat(g.fd, &st) != 0) {
    err = "no se puede abrir " + path;
    return false;
  }
  g.ex = AMediaExtractor_new();
  if (!g.ex || AMediaExtractor_setDataSourceFd(g.ex, g.fd, 0, st.st_size) != AMEDIA_OK) {
    err = "formato de archivo no reconocido";
    return false;
  }

  // Primera pista de audio (las portadas de los mp3 salen como otra pista).
  std::string mime;
  const size_t tracks = AMediaExtractor_getTrackCount(g.ex);
  for (size_t i = 0; i < tracks && !g.fmt; ++i) {
    AMediaFormat* f = AMediaExtractor_getTrackFormat(g.ex, i);
    const char* m = nullptr;
    if (f && AMediaFormat_getString(f, kMime, &m) && m && !std::strncmp(m, "audio/", 6)) {
      mime = m;
      g.fmt = f;
      AMediaExtractor_selectTrack(g.ex, i);
    } else if (f) {
      AMediaFormat_delete(f);
    }
  }
  if (!g.fmt) {
    err = "el archivo no tiene ninguna pista de audio";
    return false;
  }
  int32_t rate = 0, channels = 0, enc = kPcm16;
  AMediaFormat_getInt32(g.fmt, kRate, &rate);
  AMediaFormat_getInt32(g.fmt, kChannelsKey, &channels);

  g.codec = AMediaCodec_createDecoderByType(mime.c_str());
  if (!g.codec) {
    err = "este teléfono no sabe decodificar " + mime;
    return false;
  }
  // FLAC y WAV salen del extractor ya en PCM ("audio/raw"): el decodificador raw solo los deja
  // pasar y, si se le pide float, lo repite en su formato de salida pero entrega los datos como
  // vienen. Ahí manda la codificación de la pista (16 bits si no la dice).
  const bool raw = mime == "audio/raw";
  int32_t raw_enc = kPcm16;
  if (raw) AMediaFormat_getInt32(g.fmt, kPcmEncoding, &raw_enc);
  // Al resto se le pide float (menos conversiones); si el decodificador no acepta, 16 bits.
  if (!raw) AMediaFormat_setInt32(g.fmt, kPcmEncoding, kPcmFloat);
  if (AMediaCodec_configure(g.codec, g.fmt, nullptr, nullptr, 0) != AMEDIA_OK) {
    if (!raw) AMediaFormat_setInt32(g.fmt, kPcmEncoding, kPcm16);
    if (raw || AMediaCodec_configure(g.codec, g.fmt, nullptr, nullptr, 0) != AMEDIA_OK) {
      err = "no se pudo preparar el decodificador de " + mime;
      return false;
    }
  }
  if (AMediaCodec_start(g.codec) != AMEDIA_OK) {
    err = "no se pudo arrancar el decodificador de " + mime;
    return false;
  }
  g.started = true;

  // Lee el formato de salida real (puede cambiar: OUTPUT_FORMAT_CHANGED).
  bool have_fmt = false;
  auto read_out_format = [&]() -> bool {
    AMediaFormat* f = AMediaCodec_getOutputFormat(g.codec);
    if (!f) return true;
    int32_t r = rate, c = channels, e = kPcm16;
    AMediaFormat_getInt32(f, kRate, &r);
    AMediaFormat_getInt32(f, kChannelsKey, &c);
    AMediaFormat_getInt32(f, kPcmEncoding, &e);  // si no viene, es 16 bits
    AMediaFormat_delete(f);
    if (!out.interleaved.empty() && (r != rate || c != channels)) {
      err = "el audio cambia de formato a mitad del archivo";
      return false;
    }
    rate = r;
    channels = c;
    enc = raw ? raw_enc : e;
    if (std::getenv("OPENSTEMS_DEBUG")) std::fprintf(stderr, "[decode] %s: %d Hz %d c enc %d\n", mime.c_str(), r, c, enc);
    have_fmt = true;
    return true;
  };

  out.interleaved.clear();
  int64_t dur_us = 0;  // reserva según la duración anunciada (evita copias al crecer)
  if (AMediaFormat_getInt64(g.fmt, "durationUs", &dur_us) && dur_us > 0 && rate > 0 && channels > 0 &&
      dur_us < int64_t(kMaxSeconds * 1.1e6))
    out.interleaved.reserve(std::size_t((dur_us * rate / 1000000 + rate) * channels));
  bool in_eos = false, out_eos = false;
  int idle = 0;
  while (!out_eos) {
    if (!in_eos) {
      const ssize_t ib = AMediaCodec_dequeueInputBuffer(g.codec, kTimeoutUs);
      if (ib >= 0) {
        idle = 0;
        size_t cap = 0;
        uint8_t* buf = AMediaCodec_getInputBuffer(g.codec, ib, &cap);
        const ssize_t sz = buf ? AMediaExtractor_readSampleData(g.ex, buf, cap) : -1;
        if (sz < 0) {
          AMediaCodec_queueInputBuffer(g.codec, ib, 0, 0, 0, AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM);
          in_eos = true;
        } else {
          const int64_t pts = AMediaExtractor_getSampleTime(g.ex);
          AMediaCodec_queueInputBuffer(g.codec, ib, 0, size_t(sz), uint64_t(pts < 0 ? 0 : pts), 0);
          AMediaExtractor_advance(g.ex);
        }
      }
    }
    AMediaCodecBufferInfo info{};
    const ssize_t ob = AMediaCodec_dequeueOutputBuffer(g.codec, &info, kTimeoutUs);
    if (ob >= 0) {
      idle = 0;
      if (!have_fmt && !read_out_format()) return false;
      if (info.size > 0) {
        size_t cap = 0;
        const uint8_t* b = AMediaCodec_getOutputBuffer(g.codec, size_t(ob), &cap);
        if (!b || size_t(info.offset) + size_t(info.size) > cap) {
          err = "el decodificador devolvió un búfer no válido";
          return false;
        }
        if (!append(b + info.offset, size_t(info.size), enc, out.interleaved)) {
          err = "codificación PCM no soportada (" + std::to_string(enc) + ")";
          return false;
        }
        // Sin duración anunciada, un archivo larguísimo se decodificaría entero en memoria antes de
        // que load_audio lo rechace: se corta aquí.
        if (rate > 0 && channels > 0 && double(out.interleaved.size()) / channels / rate > kMaxSeconds * 1.05) {
          err = "la canción dura más de " + std::to_string(int(kMaxSeconds / 60)) + " minutos";
          return false;
        }
      }
      if (info.flags & AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) out_eos = true;
      AMediaCodec_releaseOutputBuffer(g.codec, size_t(ob), false);
    } else if (ob == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED) {
      if (!read_out_format()) return false;
    } else if (ob == AMEDIACODEC_INFO_TRY_AGAIN_LATER) {
      if (++idle > kMaxIdle) {
        err = in_eos ? "el decodificador no termina" : "el decodificador no avanza";
        return false;
      }
    } else if (ob != AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) {
      err = "error del decodificador (" + std::to_string(ob) + ")";
      return false;
    }
  }
  if (channels < 1) {
    err = "no se sabe cuántos canales tiene el audio";
    return false;
  }
  out.interleaved.resize(out.interleaved.size() / channels * channels);
  out.rate = rate;
  out.channels = channels;
  return true;
}

}  // namespace openstems
