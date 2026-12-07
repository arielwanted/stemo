// Motor entero (STFT -> ONNX Runtime -> iSTFT) contra el modelo PyTorch original.
// Uso: test_separate MODELO.onnx models/weights/test/stft_ref [hilos]
// Datos de models/export/make_stft_ref.py (mix.f32, ref.f32).

#include <algorithm>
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

std::vector<float> load(const std::string& path, std::size_t count) {
  std::vector<float> v(count);
  std::ifstream f(path, std::ios::binary);
  if (!f.read(reinterpret_cast<char*>(v.data()), count * sizeof(float)) || f.peek() != EOF) {
    std::fprintf(stderr, "No se pudo leer %s (¿tamaño distinto de %zu floats?)\n", path.c_str(), count);
    std::exit(2);
  }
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
    std::fprintf(stderr, "Uso: %s MODELO.onnx DIR_REF [hilos] [umbral_dB]\n", argv[0]);
    return 2;
  }
  const std::string model = argv[1], dir = argv[2];
  const int threads = argc > 3 ? std::atoi(argv[3]) : 4;
  const double min_snr = argc > 4 ? std::atof(argv[4]) : 60.0;

  const std::size_t n = std::size_t{kChannels} * kSegment;
  const auto mix = load(dir + "/mix.f32", n);
  const auto ref = load(dir + "/ref.f32", kSources * n);
  std::vector<float> out(ref.size());

  try {
    Separator sep(model, threads);
    SeparatorTimings t;
    sep.separate(mix.data(), out.data(), &t);
    std::printf("STFT %.0f ms | red %.0f ms | iSTFT %.0f ms (%d hilos)\n", t.stft_ms, t.model_ms,
                t.istft_ms, threads);
  } catch (const std::exception& e) {
    std::fprintf(stderr, "%s\n", e.what());
    return 1;
  }

  static const char* names[kSources] = {"drums", "bass", "other", "vocals"};
  double worst = 1e9;
  for (int s = 0; s < kSources; ++s) {
    const double v = snr_db(ref.data() + s * n, out.data() + s * n, n);
    worst = std::min(worst, v);
    std::printf("  %-6s SNR %.1f dB\n", names[s], v);
  }
  rusage ru{};
  getrusage(RUSAGE_SELF, &ru);
  std::printf("RAM pico %.0f MB\n", ru.ru_maxrss / 1024.0);
  const bool ok = worst > min_snr;
  std::printf("%s (peor %.1f dB, umbral %.0f dB)\n", ok ? "OK" : "FALLO", worst, min_snr);
  return ok ? 0 : 1;
}
