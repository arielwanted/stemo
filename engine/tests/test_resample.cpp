// Remuestreo contra torchaudio (datos de models/export/make_resample_ref.py).
// Uso: test_resample models/weights/test/resample_ref

#include <chrono>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <string>
#include <vector>

#include "openstems/resample.h"

using namespace openstems;

static std::vector<float> load(const std::string& path) {
  std::ifstream f(path, std::ios::binary | std::ios::ate);
  if (!f) return {};
  std::vector<float> v(static_cast<std::size_t>(f.tellg()) / sizeof(float));
  f.seekg(0);
  f.read(reinterpret_cast<char*>(v.data()), v.size() * sizeof(float));
  return v;
}

int main(int argc, char** argv) {
  const std::string dir = argc > 1 ? argv[1] : "models/weights/test/resample_ref";
  bool ok = true;
  for (int sr : {48000, 32000, 22050, 96000, 8000}) {
    const auto in = load(dir + "/" + std::to_string(sr) + ".in.f32");
    const auto ref = load(dir + "/" + std::to_string(sr) + ".out.f32");
    if (in.empty() || ref.empty()) {
      std::fprintf(stderr, "Faltan datos de %d Hz en %s\n", sr, dir.c_str());
      return 2;
    }
    Resampler r(sr, 44100);
    std::vector<float> out(r.out_length(static_cast<int64_t>(in.size())));
    const auto t0 = std::chrono::steady_clock::now();
    r.process(in.data(), static_cast<int64_t>(in.size()), out.data());
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    double s = 0, e = 0;
    const bool len_ok = out.size() == ref.size();
    for (std::size_t i = 0; len_ok && i < ref.size(); ++i) {
      s += double(ref[i]) * ref[i];
      e += (double(out[i]) - ref[i]) * (double(out[i]) - ref[i]);
    }
    const double snr = 10 * std::log10(s / std::max(e, 1e-300));
    std::printf("%6d -> 44100: %zu muestras%s  SNR %.1f dB  %.1f ms (5 s de audio)\n", sr, out.size(),
                len_ok ? "" : " ¡LONGITUD DISTINTA!", len_ok ? snr : 0.0, ms);
    ok &= len_ok && snr > 90.0;
  }
  std::printf("%s (umbral 90 dB)\n", ok ? "OK" : "FALLO");
  return ok ? 0 : 1;
}
