// Remuestreo idéntico a torchaudio.functional.resample (sinc_interp_hann,
// lowpass_filter_width = 6, rolloff = 0.99): lo que usa la referencia de demucs.

#pragma once

#include <cstdint>
#include <vector>

namespace openstems {

class Resampler {
 public:
  Resampler(int orig_rate, int new_rate);

  bool identity() const { return orig_ == new_; }
  // ceil(new * n / orig), como torchaudio.
  int64_t out_length(int64_t n) const;
  // Un canal: in[n] -> out[out_length(n)].
  void process(const float* in, int64_t n, float* out) const;

 private:
  int orig_, new_;            // reducidas por el mcd
  int width_ = 0, taps_ = 0;  // taps_ = 2 * width_ + orig_
  std::vector<float> kernel_; // [new_][taps_]
};

}  // namespace openstems
