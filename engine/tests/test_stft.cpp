// Compara la STFT / iSTFT del motor con las de PyTorch (datos de make_stft_ref.py).
// Uso: test_stft models/weights/test/stft_ref

#include <chrono>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <string>
#include <vector>

#include "openstems/stft.h"

using namespace openstems;

namespace {

constexpr int kChannels = 2, kSources = 4, kLength = 343980;
constexpr double kMinSnrDb = 90.0;

std::vector<float> load(const std::string& path, std::size_t count) {
  std::vector<float> v(count);
  std::ifstream f(path, std::ios::binary);
  if (!f.read(reinterpret_cast<char*>(v.data()), count * sizeof(float)) || f.peek() != EOF) {
    std::fprintf(stderr, "No se pudo leer %s (¿tamaño distinto de %zu floats?)\n", path.c_str(), count);
    std::exit(2);
  }
  return v;
}

double snr_db(const std::vector<float>& ref, const std::vector<float>& got, double* maxerr) {
  double s = 0, e = 0;
  *maxerr = 0;
  for (std::size_t i = 0; i < ref.size(); ++i) {
    const double d = static_cast<double>(got[i]) - ref[i];
    s += static_cast<double>(ref[i]) * ref[i];
    e += d * d;
    *maxerr = std::max(*maxerr, std::abs(d));
  }
  return 10.0 * std::log10(s / std::max(e, 1e-300));
}

template <class F>
double ms(F&& fn) {
  const auto t0 = std::chrono::steady_clock::now();
  fn();
  return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

}  // namespace

int main(int argc, char** argv) {
  const std::string dir = argc > 1 ? argv[1] : "models/weights/test/stft_ref";
  const int T = Stft::frames(kLength);
  const std::size_t plane = static_cast<std::size_t>(kFreqs) * T;
  const auto mix = load(dir + "/mix.f32", std::size_t{kChannels} * kLength);
  const auto mag = load(dir + "/mag.f32", kChannels * 2 * plane);
  const auto spec = load(dir + "/spec.f32", kSources * kChannels * 2 * plane);
  const auto wave = load(dir + "/wave.f32", std::size_t{kSources} * kChannels * kLength);
  const auto out = load(dir + "/out.f32", std::size_t{kSources} * kChannels * kLength);

  Stft stft;
  std::vector<float> mag2(mag.size()), out2(out.size());
  const double tf = ms([&] { stft.forward(mix.data(), kChannels, kLength, mag2.data()); });
  const double ti = ms([&] {
    stft.inverse(spec.data(), kSources, kChannels, kLength, wave.data(), out2.data());
  });

  double e1, e2;
  const double s1 = snr_db(mag, mag2, &e1), s2 = snr_db(out, out2, &e2);
  std::printf("STFT : SNR %.1f dB  max|dif| %.2e  %.0f ms\n", s1, e1, tf);
  std::printf("iSTFT: SNR %.1f dB  max|dif| %.2e  %.0f ms\n", s2, e2, ti);
  const bool ok = s1 > kMinSnrDb && s2 > kMinSnrDb;
  std::printf("%s (umbral %.0f dB)\n", ok ? "OK" : "FALLO", kMinSnrDb);
  return ok ? 0 : 1;
}
