// Letra (whisper.cpp) por la API C.
//   test_lyrics MODELO.bin DIR_VOZ TMPDIR [hilos]
//   test_lyrics --intro MODELO.bin DIR_VOZ TMPDIR   (voz en español tras 30 s en silencio:
//   el idioma debe detectarse donde hay voz, no en la intro)
// DIR_VOZ tiene vocals.wav del «Gran Desfile de Jericó» (3:26, la voz entra hacia el segundo 9).
// Comprueba: argumentos NULL, una voz en silencio no da letra (Whisper inventa frases en el
// silencio y deben descartarse) y la canción real: español, primera línea donde entra la voz,
// palabras en orden y nada inventado al final.
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "openstems/openstems_c.h"

namespace {

int fails = 0;
void check(bool ok, const char* what) {
  std::printf("%s %s\n", ok ? "OK  " : "FALLA", what);
  if (!ok) ++fails;
}

std::string slurp(const std::string& p) {
  std::ifstream f(p);
  std::stringstream s;
  s << f.rdbuf();
  return s.str();
}

// WAV PCM16 estéreo a 44,1 kHz con ruido muy bajo (lo que queda en una pista de voz sin voz).
void write_quiet_wav(const std::string& path, double seconds) {
  const uint32_t rate = 44100, n = uint32_t(seconds * rate);
  std::ofstream f(path, std::ios::binary);
  auto u32 = [&](uint32_t v) { f.write(reinterpret_cast<const char*>(&v), 4); };
  auto u16 = [&](uint16_t v) { f.write(reinterpret_cast<const char*>(&v), 2); };
  f.write("RIFF", 4); u32(36 + n * 4); f.write("WAVEfmt ", 8); u32(16); u16(1); u16(2);
  u32(rate); u32(rate * 4); u16(4); u16(16); f.write("data", 4); u32(n * 4);
  uint32_t seed = 1;
  for (uint32_t i = 0; i < n * 2; ++i) {
    seed = seed * 1664525u + 1013904223u;
    const int16_t s = int16_t(int(seed >> 16) % 7 - 3);
    f.write(reinterpret_cast<const char*>(&s), 2);
  }
}

// Tiempos "t" de las líneas, en orden.
std::vector<double> line_starts(const std::string& js) {
  std::vector<double> v;
  for (size_t p = js.find("{\"t\":"); p != std::string::npos; p = js.find("{\"t\":", p + 1))
    v.push_back(std::atof(js.c_str() + p + 5));
  return v;
}

}  // namespace

int intro_case(const std::string& model, const std::string& voice, const std::string& tmp) {
  char err[256] = {};
  const std::string json = tmp + "/lyrics_intro.json";
  const int rc = os_lyrics_transcribe(voice.c_str(), model.c_str(), json.c_str(), "auto", 4,
                                      nullptr, err, sizeof err);
  if (rc != OS_OK) std::printf("error: %s\n", err);
  check(rc == OS_OK, "intro: OS_OK");
  const std::string js = slurp(json);
  const auto starts = line_starts(js);
  check(js.find("\"language\":\"es\"") != std::string::npos, "intro: idioma es detectado");
  check(!starts.empty() && starts[0] > 30.0 && starts[0] < 36.0,
        "intro: la primera línea empieza donde entra la voz (30-36 s)");
  std::printf(fails ? "%d FALLOS\n" : "todo bien\n", fails);
  return fails ? 1 : 0;
}

int main(int argc, char** argv) {
  if (argc == 5 && std::string(argv[1]) == "--intro") return intro_case(argv[2], argv[3], argv[4]);
  if (argc < 4) {
    std::fprintf(stderr, "uso: test_lyrics MODELO.bin DIR_VOZ TMPDIR [hilos]\n");
    return 2;
  }
  const std::string model = argv[1], voice = argv[2], tmp = argv[3];
  const int threads = argc > 4 ? std::atoi(argv[4]) : 4;
  char err[256] = {};
  float progress = 0;

  check(os_lyrics_transcribe(nullptr, model.c_str(), "x", "es", threads, nullptr, err,
                             sizeof err) == OS_ERR_ARGS,
        "ruta NULL -> OS_ERR_ARGS");

  // Silencio: nada de letra.
  write_quiet_wav(tmp + "/vocals.wav", 20);
  const std::string quiet_json = tmp + "/lyrics.json";
  int rc = os_lyrics_transcribe(tmp.c_str(), model.c_str(), quiet_json.c_str(), "es", threads,
                                &progress, err, sizeof err);
  check(rc == OS_OK, "silencio: OS_OK");
  check(line_starts(slurp(quiet_json)).empty(), "silencio: ninguna línea");

  // Canción real.
  const std::string json = tmp + "/lyrics_song.json";
  progress = 0;
  const auto t0 = std::chrono::steady_clock::now();
  rc = os_lyrics_transcribe(voice.c_str(), model.c_str(), json.c_str(), "auto", threads, &progress,
                            err, sizeof err);
  const double secs =
      std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
  if (rc != OS_OK) std::printf("error: %s\n", err);
  check(rc == OS_OK, "canción: OS_OK");
  check(progress == 1.0f, "canción: progreso 1");
  const std::string js = slurp(json);
  const auto starts = line_starts(js);
  std::printf("     %zu líneas en %.1f s; primera en %.2f s\n", starts.size(), secs,
              starts.empty() ? -1.0 : starts[0]);
  check(js.find("\"language\":\"es\"") != std::string::npos, "canción: idioma es detectado");
  check(starts.size() >= 10, "canción: al menos 10 líneas");
  check(!starts.empty() && starts[0] > 8.0 && starts[0] < 11.0,
        "canción: la primera línea empieza donde entra la voz (8-11 s)");
  bool sorted = true;
  for (size_t i = 1; i < starts.size(); ++i) sorted = sorted && starts[i] >= starts[i - 1];
  check(sorted, "canción: líneas en orden");
  check(js.find("Amara") == std::string::npos && js.find("ubtítulos") == std::string::npos,
        "canción: sin frases inventadas en el silencio final");
  check(js.find("Jeric") != std::string::npos || js.find("jeric") != std::string::npos,
        "canción: aparece «Jericó»");

  std::printf(fails ? "%d FALLOS\n" : "todo bien\n", fails);
  return fails ? 1 : 0;
}
