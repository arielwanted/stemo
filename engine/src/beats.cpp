#include "openstems/beats.h"

#include <onnxruntime_cxx_api.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <complex>
#include <stdexcept>

namespace openstems {

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr int kNfft = 1024;
constexpr int kHop = 441;
constexpr int kBins = kNfft / 2 + 1;
constexpr int kChunk = 1500;  // cuadros por fragmento (30 s), el largo de entrenamiento
constexpr int kBorder = 6;    // cuadros que se descartan a cada lado del fragmento

// FFT compleja de kNfft puntos (radix 2, in situ).
class Fft {
 public:
  Fft() : tw_(kNfft / 2), rev_(kNfft) {
    for (int k = 0; k < kNfft / 2; ++k) {
      const double a = -2.0 * kPi * k / kNfft;
      tw_[k] = {static_cast<float>(std::cos(a)), static_cast<float>(std::sin(a))};
    }
    int bits = 0;
    while ((1 << bits) < kNfft) ++bits;
    for (int i = 0; i < kNfft; ++i) {
      int r = 0;
      for (int b = 0; b < bits; ++b) r |= ((i >> b) & 1) << (bits - 1 - b);
      rev_[i] = r;
    }
  }

  void run(std::complex<float>* a) const {
    for (int i = 0; i < kNfft; ++i)
      if (i < rev_[i]) std::swap(a[i], a[rev_[i]]);
    for (int len = 2; len <= kNfft; len <<= 1) {
      const int half = len >> 1, step = kNfft / len;
      for (int i = 0; i < kNfft; i += len) {
        for (int j = 0; j < half; ++j) {
          const std::complex<float> v = a[i + j + half] * tw_[j * step];
          a[i + j + half] = a[i + j] - v;
          a[i + j] += v;
        }
      }
    }
  }

 private:
  std::vector<std::complex<float>> tw_;
  std::vector<int> rev_;
};

double hz_to_mel(double f) {  // Slaney, como torchaudio
  const double f_sp = 200.0 / 3, min_log_hz = 1000.0, min_log_mel = min_log_hz / f_sp;
  const double logstep = std::log(6.4) / 27.0;
  return f >= min_log_hz ? min_log_mel + std::log(f / min_log_hz) / logstep : f / f_sp;
}

double mel_to_hz(double m) {
  const double f_sp = 200.0 / 3, min_log_hz = 1000.0, min_log_mel = min_log_hz / f_sp;
  const double logstep = std::log(6.4) / 27.0;
  return m >= min_log_mel ? min_log_hz * std::exp(logstep * (m - min_log_mel)) : f_sp * m;
}

// torchaudio.functional.melscale_fbanks(513, 30, 11000, 128, 22050, norm=None, "slaney"),
// guardada por banda: fb[mel][bin].
std::vector<float> mel_bank() {
  std::array<double, kBins> freqs;
  for (int k = 0; k < kBins; ++k) freqs[k] = (kBeatRate / 2) * double(k) / (kBins - 1);
  const double m_min = hz_to_mel(30.0), m_max = hz_to_mel(11000.0);
  std::array<double, kBeatMels + 2> f_pts;
  for (int i = 0; i < kBeatMels + 2; ++i)
    f_pts[i] = mel_to_hz(m_min + (m_max - m_min) * i / (kBeatMels + 1));
  std::vector<float> fb(std::size_t{kBeatMels} * kBins);
  for (int m = 0; m < kBeatMels; ++m) {
    for (int k = 0; k < kBins; ++k) {
      const double down = (freqs[k] - f_pts[m]) / (f_pts[m + 1] - f_pts[m]);
      const double up = (f_pts[m + 2] - freqs[k]) / (f_pts[m + 2] - f_pts[m + 1]);
      fb[std::size_t(m) * kBins + k] = static_cast<float>(std::max(0.0, std::min(down, up)));
    }
  }
  return fb;
}

inline int64_t reflect(int64_t i, int64_t n) {
  if (i < 0) return -i;
  if (i >= n) return 2 * (n - 1) - i;
  return i;
}

// Funde picos a ≤ 1 cuadro del anterior en su media (deduplicate_peaks de beat_this).
std::vector<double> dedupe(const std::vector<int>& peaks) {
  std::vector<double> out;
  if (peaks.empty()) return out;
  double p = peaks[0];
  int c = 1;
  for (size_t i = 1; i < peaks.size(); ++i) {
    if (peaks[i] - p <= 1) {
      ++c;
      p += (peaks[i] - p) / c;
    } else {
      out.push_back(p);
      p = peaks[i];
      c = 1;
    }
  }
  out.push_back(p);
  return out;
}

std::vector<double> pick(const float* v, int n) {
  std::vector<int> peaks;
  for (int t = 0; t < n; ++t) {
    if (!(v[t] > 0.0f)) continue;
    bool top = true;  // max_pool1d(7, 1, 3): igual al máximo de su ventana
    for (int d = -3; d <= 3 && top; ++d) {
      const int u = t + d;
      if (u >= 0 && u < n && v[u] > v[t]) top = false;
    }
    if (top) peaks.push_back(t);
  }
  std::vector<double> s = dedupe(peaks);
  for (double& x : s) x /= kBeatFps;
  return s;
}

}  // namespace

std::vector<float> beat_log_mel(const float* mono, int64_t n, int* frames) {
  static const std::vector<float> fb = mel_bank();
  static const Fft fft;
  const int T = n > kNfft / 2 ? static_cast<int>(1 + n / kHop) : 0;  // reflejo: n > 512
  if (frames) *frames = T;
  std::vector<float> out(std::size_t(T) * kBeatMels);
  std::array<float, kNfft> win;
  for (int i = 0; i < kNfft; ++i)
    win[i] = static_cast<float>(0.5 - 0.5 * std::cos(2.0 * kPi * i / kNfft));  // periódica
  const float scale = 1.0f / std::sqrt(float(kNfft));  // normalized="frame_length"
  std::vector<std::complex<float>> z(kNfft);
  std::array<float, kBins> mag[2];
  // Dos cuadros reales por FFT compleja: uno en la parte real y otro en la imaginaria.
  for (int t = 0; t < T; t += 2) {
    const bool two = t + 1 < T;
    for (int i = 0; i < kNfft; ++i) {
      const int64_t a = int64_t(t) * kHop + i - kNfft / 2;
      const float re = mono[reflect(a, n)] * win[i];
      const float im = two ? mono[reflect(a + kHop, n)] * win[i] : 0.0f;
      z[i] = {re, im};
    }
    fft.run(z.data());
    for (int k = 0; k < kBins; ++k) {
      const std::complex<float> zk = z[k], zn = std::conj(z[(kNfft - k) % kNfft]);
      mag[0][k] = std::abs((zk + zn) * 0.5f) * scale;
      mag[1][k] = std::abs((zk - zn) * std::complex<float>(0.0f, -0.5f)) * scale;
    }
    for (int j = 0; j < (two ? 2 : 1); ++j) {
      float* dst = out.data() + std::size_t(t + j) * kBeatMels;
      for (int m = 0; m < kBeatMels; ++m) {
        const float* w = fb.data() + std::size_t(m) * kBins;
        float s = 0;
        for (int k = 0; k < kBins; ++k) s += w[k] * mag[j][k];
        dst[m] = std::log1p(1000.0f * s);
      }
    }
  }
  return out;
}

BeatGrid beat_peaks(const float* beat, const float* down, int frames) {
  BeatGrid g;
  g.beats = pick(beat, frames);
  std::vector<double> d = pick(down, frames);
  if (!g.beats.empty()) {
    for (double& x : d) {  // al pulso más cercano (el primero si empatan, como argmin)
      auto it = std::lower_bound(g.beats.begin(), g.beats.end(), x);
      size_t i = size_t(it - g.beats.begin());
      if (i == g.beats.size() ||
          (i > 0 && std::abs(g.beats[i - 1] - x) <= std::abs(g.beats[i] - x)))
        --i;
      x = g.beats[i];
    }
  }
  std::sort(d.begin(), d.end());
  d.erase(std::unique(d.begin(), d.end()), d.end());
  g.downbeats = std::move(d);
  return g;
}

struct BeatTracker::Impl {
  Ort::Env env{ORT_LOGGING_LEVEL_WARNING, "openstems-beats"};
  Ort::Session session{nullptr};
  Ort::MemoryInfo cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
};

BeatTracker::BeatTracker(const std::string& model_path, int threads)
    : impl_(std::make_unique<Impl>()) {
  try {
    Ort::SessionOptions so;
    if (threads > 0) so.SetIntraOpNumThreads(threads);
    so.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
    so.DisableMemPattern();  // la longitud del fragmento cambia (el último o uno corto)
    impl_->session = Ort::Session(impl_->env, model_path.c_str(), so);
  } catch (const Ort::Exception& e) {
    throw std::runtime_error(std::string("ONNX Runtime: ") + e.what());
  }
}

BeatTracker::~BeatTracker() = default;

void BeatTracker::logits(const float* spect, int frames, std::vector<float>& beat,
                         std::vector<float>& down, float* progress) {
  beat.assign(std::max(frames, 0), -1000.0f);
  down.assign(std::max(frames, 0), -1000.0f);
  if (frames <= 0) return;
  // split_piece(avoid_short_end=True): el último fragmento acaba justo al final.
  std::vector<int> starts;
  for (int s = -kBorder; s < frames - kBorder; s += kChunk - 2 * kBorder) starts.push_back(s);
  if (frames > kChunk - 2 * kBorder) starts.back() = frames - (kChunk - kBorder);

  const char* in_names[] = {"spect"};
  const char* out_names[] = {"beat", "downbeat"};
  std::vector<float> buf;
  // «keep_first»: se recorren al revés para que gane el fragmento anterior en los solapes.
  for (size_t c = 0; c < starts.size(); ++c) {
    const int s = starts[starts.size() - 1 - c];
    const int lo = std::max(s, 0), hi = std::min(s + kChunk, frames);
    const int left = std::max(0, -s), right = std::max(0, std::min(kBorder, s + kChunk - frames));
    const int len = left + (hi - lo) + right;
    buf.assign(std::size_t(len) * kBeatMels, 0.0f);
    std::copy(spect + std::size_t(lo) * kBeatMels, spect + std::size_t(hi) * kBeatMels,
              buf.begin() + std::size_t(left) * kBeatMels);
    const std::array<int64_t, 3> shape{1, len, kBeatMels};
    Ort::Value in = Ort::Value::CreateTensor<float>(impl_->cpu, buf.data(), buf.size(),
                                                    shape.data(), shape.size());
    std::vector<Ort::Value> out;
    try {
      out = impl_->session.Run(Ort::RunOptions{nullptr}, in_names, &in, 1, out_names, 2);
    } catch (const Ort::Exception& e) {
      throw std::runtime_error(std::string("ONNX Runtime: ") + e.what());
    }
    const float* pb = out[0].GetTensorData<float>();
    const float* pd = out[1].GetTensorData<float>();
    for (int j = kBorder; j < len - kBorder; ++j) {
      const int t = s + j;
      if (t < 0 || t >= frames) continue;
      beat[t] = pb[j];
      down[t] = pd[j];
    }
    if (progress) *progress = float(c + 1) / float(starts.size());
  }
}

BeatGrid BeatTracker::track(const float* mono, int64_t n, float* progress) {
  int frames = 0;
  const std::vector<float> spect = beat_log_mel(mono, n, &frames);
  std::vector<float> beat, down;
  logits(spect.data(), frames, beat, down, progress);
  return beat_peaks(beat.data(), down.data(), frames);
}

}  // namespace openstems
