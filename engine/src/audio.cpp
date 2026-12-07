#include "openstems/audio.h"

#include <cstdio>
#include <cstring>
#include <memory>

#include "openstems/resample.h"

namespace openstems {

namespace {

constexpr int kOutRate = 44100;

uint32_t u32(const unsigned char* p) { return p[0] | p[1] << 8 | p[2] << 16 | uint32_t(p[3]) << 24; }
uint16_t u16(const unsigned char* p) { return static_cast<uint16_t>(p[0] | p[1] << 8); }

}  // namespace

bool decode_wav(const std::string& path, PcmAudio& out, std::string& err) {
  std::unique_ptr<std::FILE, int (*)(std::FILE*)> f(std::fopen(path.c_str(), "rb"), std::fclose);
  if (!f) {
    err = "no se puede abrir " + path;
    return false;
  }
  unsigned char h[12];
  if (std::fread(h, 1, 12, f.get()) != 12 || std::memcmp(h, "RIFF", 4) || std::memcmp(h + 8, "WAVE", 4)) {
    err = "no es un WAV";
    return false;
  }
  int format = 0, channels = 0, bits = 0;
  uint32_t rate = 0;
  bool have_fmt = false;
  unsigned char ch[8];
  while (std::fread(ch, 1, 8, f.get()) == 8) {
    const uint32_t size = u32(ch + 4);
    if (!std::memcmp(ch, "fmt ", 4)) {
      unsigned char fm[40] = {};
      if (size < 16 || std::fread(fm, 1, size < 40 ? size : 40, f.get()) != (size < 40 ? size : 40)) break;
      format = u16(fm);
      channels = u16(fm + 2);
      rate = u32(fm + 4);
      bits = u16(fm + 14);
      if (format == 0xFFFE && size >= 26) format = u16(fm + 24);  // subformato de EXTENSIBLE
      if (size > 40) std::fseek(f.get(), long(size - 40), SEEK_CUR);
      have_fmt = true;
    } else if (!std::memcmp(ch, "data", 4)) {
      if (!have_fmt) break;
      const bool pcm = format == 1 && (bits == 8 || bits == 16 || bits == 24 || bits == 32);
      const bool flt = format == 3 && bits == 32;
      if ((!pcm && !flt) || channels < 1 || rate == 0) {
        err = "WAV no soportado (formato " + std::to_string(format) + ", " + std::to_string(bits) + " bits)";
        return false;
      }
      const int bps = bits / 8;
      // El tamaño del encabezado puede mentir (hasta 4 GB): se limita a lo que queda en el archivo.
      const long here = std::ftell(f.get());
      std::fseek(f.get(), 0, SEEK_END);
      const long end = std::ftell(f.get());
      std::fseek(f.get(), here, SEEK_SET);
      const uint32_t avail = (here >= 0 && end > here) ? uint32_t(end - here) : 0;
      const uint32_t want = size < avail ? size : avail;
      std::vector<unsigned char> raw(want);
      raw.resize(std::fread(raw.data(), 1, want, f.get()));  // tolera un tamaño mal escrito
      const std::size_t n = raw.size() / bps / channels * channels;
      out.interleaved.resize(n);
      const unsigned char* p = raw.data();
      for (std::size_t i = 0; i < n; ++i, p += bps) {
        float v;
        if (flt) {
          std::memcpy(&v, p, 4);
        } else if (bits == 8) {
          v = (p[0] - 128) / 128.0f;
        } else if (bits == 16) {
          v = int16_t(u16(p)) / 32768.0f;
        } else if (bits == 24) {
          v = int32_t(uint32_t(p[0]) << 8 | uint32_t(p[1]) << 16 | uint32_t(p[2]) << 24) / 2147483648.0f;
        } else {
          v = int32_t(u32(p)) / 2147483648.0f;
        }
        out.interleaved[i] = v;
      }
      out.rate = int(rate);
      out.channels = channels;
      return true;
    } else {
      std::fseek(f.get(), long(size + (size & 1)), SEEK_CUR);
    }
  }
  err = "WAV sin datos de audio";
  return false;
}

#ifndef __ANDROID__
bool decode_file(const std::string& path, PcmAudio& out, std::string& err) {
  return decode_wav(path, out, err);
}
#endif

bool load_audio(const std::string& path, Audio44k& out, std::string& err) {
  PcmAudio pcm;
  if (!decode_file(path, pcm, err)) return false;
  const int ch = pcm.channels;
  if (ch < 1 || pcm.rate < 1000 || pcm.rate > 768000) {
    err = "formato de audio no válido (" + std::to_string(pcm.rate) + " Hz, " + std::to_string(ch) + " canales)";
    return false;
  }
  const int64_t frames = int64_t(pcm.interleaved.size()) / ch;
  if (frames == 0) {
    err = "el archivo no tiene audio";
    return false;
  }
  if (double(frames) / pcm.rate > kMaxSeconds) {
    err = "la canción dura más de " + std::to_string(int(kMaxSeconds / 60)) + " minutos";
    return false;
  }
  Resampler rs(pcm.rate, kOutRate);
  out.frames = rs.out_length(frames);
  out.planar.assign(std::size_t(2 * out.frames), 0.0f);
  out.source_rate = pcm.rate;
  out.source_channels = ch;
  std::vector<float> mono(static_cast<std::size_t>(frames));
  for (int c = 0; c < (ch == 1 ? 1 : 2); ++c) {
    for (int64_t i = 0; i < frames; ++i) mono[i] = pcm.interleaved[std::size_t(i * ch + c)];
    if (c == 1 || ch == 1) pcm.interleaved = {};  // ya no hace falta: libera RAM
    rs.process(mono.data(), frames, out.planar.data() + c * out.frames);
  }
  if (ch == 1) std::memcpy(out.planar.data() + out.frames, out.planar.data(), sizeof(float) * out.frames);
  return true;
}

}  // namespace openstems
