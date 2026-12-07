// Prueba de acordes (Chordino).
//   test_chords                     -> progresión sintética C G Am F (debe reconocerla)
//   test_chords a.wav [b.wav ...]   -> suma los WAV en mono, imprime los acordes y el tiempo
//                                      (lector WAV propio: sin MediaCodec, vale en adb shell)
//   test_chords --dir DIR            -> os_chords_detect sobre DIR/{bass,other}.wav -> DIR/chords.json
//   test_chords --capi TMPDIR        -> sintético escrito como bass/other.wav y pasado por la API C
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

#include "openstems/audio.h"
#include "openstems/chords.h"
#include "openstems/openstems_c.h"

using namespace openstems;

namespace {

constexpr double kPi = 3.14159265358979323846;

// Nota con armónicos que decaen y ataque/caída suaves (algo parecido a un piano eléctrico).
void add_note(std::vector<float>& x, float rate, double t0, double dur, int midi, float amp) {
  const double f0 = 440.0 * std::pow(2.0, (midi - 69) / 12.0);
  const size_t a = static_cast<size_t>(t0 * rate), n = static_cast<size_t>(dur * rate);
  for (size_t i = 0; i < n && a + i < x.size(); ++i) {
    const double t = i / static_cast<double>(rate);
    const double env = std::min(1.0, t / 0.01) * std::exp(-t * 0.8) * std::min(1.0, (dur - t) / 0.02);
    double s = 0;
    for (int h = 1; h <= 6; ++h) s += std::sin(2 * kPi * f0 * h * t) / (h * h);
    x[a + i] += static_cast<float>(amp * env * s);
  }
}

std::string root_of(const std::string& label) {
  if (label.size() >= 2 && (label[1] == '#' || label[1] == 'b')) return label.substr(0, 2);
  return label.substr(0, 1);
}

bool is_minor(const std::string& label) {
  const std::string q = label.substr(root_of(label).size());
  return q.rfind("m", 0) == 0 && q.rfind("maj", 0) != 0;
}

void write_wav16(const std::string& path, const std::vector<float>& x, int rate) {
  FILE* f = std::fopen(path.c_str(), "wb");
  if (!f) return;
  auto u32 = [&](uint32_t v) { std::fwrite(&v, 4, 1, f); };
  auto u16 = [&](uint16_t v) { std::fwrite(&v, 2, 1, f); };
  const uint32_t bytes = static_cast<uint32_t>(x.size() * 2);
  std::fwrite("RIFF", 1, 4, f); u32(36 + bytes); std::fwrite("WAVEfmt ", 1, 8, f);
  u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16);
  std::fwrite("data", 1, 4, f); u32(bytes);
  for (float v : x) {
    const int16_t s = static_cast<int16_t>(std::lrint(std::max(-1.0f, std::min(1.0f, v)) * 32767));
    std::fwrite(&s, 2, 1, f);
  }
  std::fclose(f);
}

int run_capi(const std::string& dir) {
  const std::string json = dir + "/chords.json";
  float progress = -1;
  char err[512];
  const auto t0 = std::chrono::steady_clock::now();
  const int rc = os_chords_detect(dir.c_str(), json.c_str(), &progress, err, sizeof err);
  const double sec = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
  if (rc != OS_OK) { std::fprintf(stderr, "os_chords_detect: %d %s\n", rc, err); return 1; }
  FILE* f = std::fopen(json.c_str(), "rb");
  if (!f) { std::fprintf(stderr, "no hay %s\n", json.c_str()); return 1; }
  std::string s;
  char b[4096];
  for (size_t n; (n = std::fread(b, 1, sizeof b, f)) > 0;) s.append(b, n);
  std::fclose(f);
  size_t count = 0;
  for (size_t p = 0; (p = s.find("\"label\"", p)) != std::string::npos; ++p) ++count;
  std::printf("%s", s.size() < 4000 ? s.c_str() : (s.substr(0, 4000) + "...\n").c_str());
  std::printf("chords.json: %zu acordes, %zu bytes, progreso %.2f, %.2f s\n", count, s.size(),
              progress, sec);
  return (count > 0 && progress == 1.0f && s.rfind("{\"version\":1", 0) == 0) ? 0 : 1;
}

int synthetic(const char* capi_dir = nullptr) {
  const float rate = 44100;
  const double len = 4.0;
  struct Ch { const char* root; bool minor; int bass; std::vector<int> notes; };
  const std::vector<Ch> prog = {
      {"C", false, 36, {60, 64, 67}}, {"G", false, 43, {59, 62, 67}},
      {"A", true, 45, {60, 64, 69}},  {"F", false, 41, {60, 65, 69}}};
  std::vector<float> x(static_cast<size_t>(rate * len * prog.size() * 2), 0.0f);
  for (int rep = 0; rep < 2; ++rep)
    for (size_t c = 0; c < prog.size(); ++c) {
      const double t0 = (rep * prog.size() + c) * len;
      for (int b = 0; b < 4; ++b) {  // 4 golpes por acorde
        add_note(x, rate, t0 + b, 1.0, prog[c].bass, 0.25f);
        for (int m : prog[c].notes) add_note(x, rate, t0 + b, 1.0, m, 0.15f);
      }
    }
  if (capi_dir) {  // bajo y acordes por separado, como los escribe la separación
    std::vector<float> bass(x.size(), 0.0f), other(x.size(), 0.0f);
    for (int rep = 0; rep < 2; ++rep)
      for (size_t c = 0; c < prog.size(); ++c) {
        const double t0 = (rep * prog.size() + c) * len;
        for (int b = 0; b < 4; ++b) {
          add_note(bass, rate, t0 + b, 1.0, prog[c].bass, 0.25f);
          for (int m : prog[c].notes) add_note(other, rate, t0 + b, 1.0, m, 0.15f);
        }
      }
    write_wav16(std::string(capi_dir) + "/bass.wav", bass, static_cast<int>(rate));
    write_wav16(std::string(capi_dir) + "/other.wav", other, static_cast<int>(rate));
    return run_capi(capi_dir);
  }
  const auto ev = detect_chords(x.data(), x.size(), rate);
  int ok = 0, total = 0;
  // En el centro de cada tramo, el acorde vigente debe tener la raíz y el modo correctos.
  for (int rep = 0; rep < 2; ++rep)
    for (size_t c = 0; c < prog.size(); ++c) {
      const double tm = (rep * prog.size() + c + 0.5) * len;
      std::string cur = "N";
      for (const auto& e : ev) if (e.time <= tm) cur = e.label;
      const bool good = root_of(cur) == prog[c].root && is_minor(cur) == prog[c].minor;
      std::printf("  %5.1f s  esperado %s%s  obtenido %-8s %s\n", tm, prog[c].root,
                  prog[c].minor ? "m" : "", cur.c_str(), good ? "OK" : "MAL");
      ok += good;
      ++total;
    }
  for (const auto& e : ev) {
    std::printf("  [%6.2f] %-8s", e.time, e.label.c_str());
    for (int n : e.notes) std::printf(" %d", n);
    std::printf("\n");
  }
  std::printf("sintético: %d/%d\n", ok, total);
  return ok == total ? 0 : 1;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 2) return synthetic();
  if (argc == 3 && std::string(argv[1]) == "--capi") return synthetic(argv[2]);
  if (argc == 3 && std::string(argv[1]) == "--dir") return run_capi(argv[2]);

  std::vector<float> mono;
  int rate = 0;
  for (int i = 1; i < argc; ++i) {
    PcmAudio a;
    std::string err;
    if (!decode_wav(argv[i], a, err)) { std::fprintf(stderr, "%s: %s\n", argv[i], err.c_str()); return 2; }
    if (rate == 0) rate = a.rate;
    if (a.rate != rate) { std::fprintf(stderr, "frecuencias distintas\n"); return 2; }
    const size_t frames = a.interleaved.size() / a.channels;
    if (mono.size() < frames) mono.resize(frames, 0.0f);
    for (size_t f = 0; f < frames; ++f) {
      float s = 0;
      for (int c = 0; c < a.channels; ++c) s += a.interleaved[f * a.channels + c];
      mono[f] += s / a.channels;
    }
  }
  const auto t0 = std::chrono::steady_clock::now();
  const auto ev = detect_chords(mono.data(), mono.size(), static_cast<float>(rate));
  const double sec = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
  for (const auto& e : ev) {
    std::printf("%7.2f  %-8s", e.time, e.label.c_str());
    for (int n : e.notes) std::printf(" %d", n);
    std::printf("\n");
  }
  std::printf("%zu acordes, %.1f s de audio en %.2f s\n", ev.size(), mono.size() / double(rate), sec);
  return ev.empty() ? 1 : 0;
}
