// Canción entera (troceo + solape + fundido) contra demucs con shifts=0.
// Uso: test_track MODELO.ort models/weights/test/song_ref [hilos] [umbral_dB]
// Datos de models/export/make_song_ref.py (mix.f32 [2][L], ref.f32 [4][2][L]).

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <string>
#include <vector>

#include <sys/resource.h>

#include "openstems/separator.h"

using namespace openstems;

namespace {

std::vector<float> load(const std::string& path) {
  std::ifstream f(path, std::ios::binary | std::ios::ate);
  if (!f) {
    std::fprintf(stderr, "No se pudo abrir %s\n", path.c_str());
    std::exit(2);
  }
  std::vector<float> v(static_cast<std::size_t>(f.tellg()) / sizeof(float));
  f.seekg(0);
  f.read(reinterpret_cast<char*>(v.data()), v.size() * sizeof(float));
  return v;
}

double snr_db(const float* ref, const float* got, std::size_t n) {
  double s = 0, e = 0;
  for (std::size_t i = 0; i < n; ++i) {
    const double d = static_cast<double>(got[i]) - ref[i];
    s += static_cast<double>(ref[i]) * ref[i];
    e += d * d;
  }
  return 10.0 * std::log10(s / std::max(e, 1e-300));
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 3) {
    std::fprintf(stderr, "Uso: %s MODELO DIR_REF [hilos] [umbral_dB]\n", argv[0]);
    return 2;
  }
  const std::string model = argv[1], dir = argv[2];
  const int threads = argc > 3 ? std::atoi(argv[3]) : 4;
  const double min_snr = argc > 4 ? std::atof(argv[4]) : 60.0;

  const auto mix = load(dir + "/mix.f32");
  const auto ref = load(dir + "/ref.f32");
  const int64_t L = static_cast<int64_t>(mix.size() / kChannels);
  if (ref.size() != std::size_t(kSources) * kChannels * L) {
    std::fprintf(stderr, "ref.f32 no cuadra con mix.f32\n");
    return 2;
  }

  std::vector<float> out(ref.size(), 0.0f);
  int64_t next = 0;
  bool contiguous = true;
  int blocks = 0;
  const auto sink = [&](const float* block, int64_t offset, int count) {
    contiguous &= offset == next;
    next = offset + count;
    ++blocks;
    for (int sc = 0; sc < kSources * kChannels; ++sc)
      std::copy(block + std::size_t(sc) * count, block + std::size_t(sc + 1) * count,
                out.data() + std::size_t(sc) * L + offset);
  };

  double secs = 0;
  try {
    Separator sep(model, threads);
    const auto t0 = std::chrono::steady_clock::now();
    sep.separate_track(mix.data(), L, sink);
    secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
  } catch (const std::exception& e) {
    std::fprintf(stderr, "%s\n", e.what());
    return 1;
  }
  contiguous &= next == L;
  std::printf("%.1f s de audio en %.1f s (%d tramos, %d hilos)%s\n", double(L) / kSampleRate, secs,
              blocks, threads, contiguous ? "" : "  ¡TRAMOS CON HUECOS!");

  static const char* names[kSources] = {"drums", "bass", "other", "vocals"};
  const std::size_t n = std::size_t(kChannels) * L;
  double worst = 1e9;
  for (int s = 0; s < kSources; ++s) {
    const double v = snr_db(ref.data() + s * n, out.data() + s * n, n);
    worst = std::min(worst, v);
    std::printf("  %-6s SNR %.1f dB\n", names[s], v);
  }
  rusage ru{};
  getrusage(RUSAGE_SELF, &ru);
  std::printf("RAM pico %.0f MB (incluye mix, ref y salida completos de la prueba: %.0f MB)\n",
              ru.ru_maxrss / 1024.0, (mix.size() + ref.size() + out.size()) * 4 / 1048576.0);
  const bool ok = contiguous && worst > min_snr;
  std::printf("%s (peor %.1f dB, umbral %.0f dB)\n", ok ? "OK" : "FALLO", worst, min_snr);
  return ok ? 0 : 1;
}
