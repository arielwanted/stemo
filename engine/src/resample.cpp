#include "openstems/resample.h"

#include <algorithm>
#include <cmath>
#include <numeric>
#include <stdexcept>

namespace openstems {

Resampler::Resampler(int orig_rate, int new_rate) {
  if (orig_rate <= 0 || new_rate <= 0) throw std::invalid_argument("frecuencia no válida");
  const int g = std::gcd(orig_rate, new_rate);
  orig_ = orig_rate / g;
  new_ = new_rate / g;
  if (identity()) return;

  constexpr double kWidth = 6.0, kRolloff = 0.99, kPi = 3.14159265358979323846;
  const double base = std::min(orig_, new_) * kRolloff;
  width_ = static_cast<int>(std::ceil(kWidth * orig_ / base));
  taps_ = 2 * width_ + orig_;
  kernel_.resize(static_cast<std::size_t>(new_) * taps_);
  const double scale = base / orig_;
  for (int k = 0; k < new_; ++k) {
    for (int j = 0; j < taps_; ++j) {
      // torchaudio: t = (-k / new + (j - width) / orig) * base, recortado a ±width
      double t = (-static_cast<double>(k) / new_ + static_cast<double>(j - width_) / orig_) * base;
      t = std::clamp(t, -kWidth, kWidth);
      const double c = std::cos(t * kPi / kWidth / 2);
      const double tp = t * kPi;
      const double sinc = tp == 0.0 ? 1.0 : std::sin(tp) / tp;
      kernel_[std::size_t(k) * taps_ + j] = static_cast<float>(sinc * c * c * scale);
    }
  }
}

int64_t Resampler::out_length(int64_t n) const {
  if (identity()) return n;
  return (static_cast<int64_t>(new_) * n + orig_ - 1) / orig_;
}

void Resampler::process(const float* in, int64_t n, float* out) const {
  if (identity()) {
    std::copy(in, in + n, out);
    return;
  }
  // Entrada con relleno de ceros: width a la izquierda, width + orig a la derecha.
  const int64_t total = out_length(n);
  for (int64_t b = 0; b * new_ < total; ++b) {
    const int64_t base = b * orig_ - width_;  // índice en 'in' del tap 0
    const int64_t lo = std::max<int64_t>(0, -base), hi = std::min<int64_t>(taps_, n - base);
    for (int k = 0; k < new_; ++k) {
      const int64_t o = b * new_ + k;
      if (o >= total) break;
      const float* ker = kernel_.data() + std::size_t(k) * taps_;
      float acc = 0.0f;
      for (int64_t j = lo; j < hi; ++j) acc += in[base + j] * ker[j];
      out[o] = acc;
    }
  }
}

}  // namespace openstems
