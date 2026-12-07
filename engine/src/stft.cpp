#include "openstems/stft.h"

#include <cmath>
#include <stdexcept>

namespace openstems {

namespace {

constexpr int kHalf = kNfft / 2;
constexpr double kPi = 3.14159265358979323846;

// Índice con relleno "reflect" de PyTorch (sin repetir el borde).
inline int reflect(int i, int n) {
  while (i < 0 || i >= n) {
    if (i < 0) i = -i;
    if (i >= n) i = 2 * (n - 1) - i;
  }
  return i;
}

}  // namespace

RealFft::RealFft() : tw_(kHalf / 2), split_(kHalf + 1), rev_(kHalf) {
  for (int k = 0; k < kHalf / 2; ++k) {
    double a = -2.0 * kPi * k / kHalf;
    tw_[k] = {static_cast<float>(std::cos(a)), static_cast<float>(std::sin(a))};
  }
  for (int k = 0; k <= kHalf; ++k) {
    double a = -2.0 * kPi * k / kNfft;
    split_[k] = {static_cast<float>(std::cos(a)), static_cast<float>(std::sin(a))};
  }
  int bits = 0;
  while ((1 << bits) < kHalf) ++bits;
  for (int i = 0; i < kHalf; ++i) {
    int r = 0;
    for (int b = 0; b < bits; ++b) r |= ((i >> b) & 1) << (bits - 1 - b);
    rev_[i] = r;
  }
}

void RealFft::fft(std::complex<float>* a) const {
  for (int i = 0; i < kHalf; ++i)
    if (i < rev_[i]) std::swap(a[i], a[rev_[i]]);
  for (int len = 2; len <= kHalf; len <<= 1) {
    const int half = len >> 1, step = kHalf / len;
    for (int i = 0; i < kHalf; i += len) {
      for (int j = 0; j < half; ++j) {
        const std::complex<float> w = tw_[j * step];
        const std::complex<float> u = a[i + j];
        const std::complex<float> v = a[i + j + half] * w;
        a[i + j] = u + v;
        a[i + j + half] = u - v;
      }
    }
  }
}

void RealFft::forward(const float* in, std::complex<float>* out) const {
  std::complex<float> z[kHalf];
  for (int n = 0; n < kHalf; ++n) z[n] = {in[2 * n], in[2 * n + 1]};
  fft(z);
  // X[k] = E[k] + e^{-2πik/N} O[k],  E = (Z[k] + Z*[M-k]) / 2,  O = (Z[k] - Z*[M-k]) / 2i
  for (int k = 0; k <= kHalf; ++k) {
    const std::complex<float> zk = z[k % kHalf];
    const std::complex<float> zm = std::conj(z[(kHalf - k) % kHalf]);
    const std::complex<float> e = (zk + zm) * 0.5f;
    const std::complex<float> d = (zk - zm) * 0.5f;
    const std::complex<float> o = {d.imag(), -d.real()};  // d / i
    out[k] = e + split_[k] * o;
  }
}

void RealFft::inverse(const std::complex<float>* in, float* out) const {
  std::complex<float> z[kHalf];
  const std::complex<float> x0 = {in[0].real(), 0.f};
  const std::complex<float> xm = {in[kHalf].real(), 0.f};
  for (int k = 0; k < kHalf; ++k) {
    const std::complex<float> xk = k == 0 ? x0 : in[k];
    const std::complex<float> xc = std::conj(k == 0 ? xm : in[kHalf - k]);
    const std::complex<float> e = xk + xc;
    const std::complex<float> o = (xk - xc) * std::conj(split_[k]);  // e^{+2πik/N}
    // Z = E + iO; la IFFT se hace como conj(FFT(conj(Z))).
    z[k] = std::conj(e + std::complex<float>{-o.imag(), o.real()});
  }
  fft(z);
  // z = conj(...) = 2 * (x_par + i x_impar) * M  ->  suma sin normalizar = N * irfft
  for (int n = 0; n < kHalf; ++n) {
    out[2 * n] = z[n].real();
    out[2 * n + 1] = -z[n].imag();
  }
}

Stft::Stft() : window_(kNfft) {
  for (int n = 0; n < kNfft; ++n)
    window_[n] = static_cast<float>(0.5 - 0.5 * std::cos(2.0 * kPi * n / kNfft));
}

void Stft::forward(const float* mix, int channels, int length, float* mag) const {
  if (length <= kNfft) throw std::invalid_argument("Stft::forward: segmento demasiado corto");
  const int T = frames(length);
  const int pad = kHop / 2 * 3;                     // demucs: pad1d(x, (pad, pad + T*hop - L))
  const int len1 = length + 2 * pad + T * kHop - length;
  const int off = kNfft / 2;                        // torch.stft(center=True)
  const float scale = 1.0f / std::sqrt(static_cast<float>(kNfft));  // normalized=True
  std::vector<float> frame(kNfft);
  std::vector<std::complex<float>> bins(kHalf + 1);
  const std::size_t plane = static_cast<std::size_t>(kFreqs) * T;

  for (int c = 0; c < channels; ++c) {
    const float* x = mix + static_cast<std::size_t>(c) * length;
    float* re = mag + (2 * c) * plane;
    float* im = mag + (2 * c + 1) * plane;
    for (int k = 0; k < T; ++k) {
      const int start = (k + 2) * kHop - off;       // demucs se queda con las tramas 2..T+1
      for (int n = 0; n < kNfft; ++n) {
        const int i1 = reflect(start + n, len1);    // relleno de torch.stft
        const int i0 = reflect(i1 - pad, length);   // relleno de pad1d
        frame[n] = x[i0] * window_[n];
      }
      fft_.forward(frame.data(), bins.data());
      for (int f = 0; f < kFreqs; ++f) {
        re[static_cast<std::size_t>(f) * T + k] = bins[f].real() * scale;
        im[static_cast<std::size_t>(f) * T + k] = bins[f].imag() * scale;
      }
    }
  }
}

void Stft::inverse(const float* spec, int sources, int channels, int length,
                   const float* wave, float* out) const {
  const int T = frames(length);
  const int pad = kHop / 2 * 3;
  const int nframes = T + 4;                        // demucs añade 2 tramas vacías a cada lado
  const int olaLen = kNfft + kHop * (nframes - 1);
  const int base = kNfft / 2 + pad;                 // center=True y recorte [pad : pad+L]
  const float scale = 1.0f / std::sqrt(static_cast<float>(kNfft));  // irfft "ortho"
  const std::size_t plane = static_cast<std::size_t>(kFreqs) * T;

  // Envolvente de la ventana² (cuenta todas las tramas, también las vacías).
  std::vector<float> env(olaLen, 0.f);
  for (int t = 0; t < nframes; ++t)
    for (int n = 0; n < kNfft; ++n) env[t * kHop + n] += window_[n] * window_[n];

  std::vector<float> ola(olaLen);
  std::vector<float> frame(kNfft);
  std::vector<std::complex<float>> bins(kHalf + 1);

  for (int s = 0; s < sources; ++s) {
    for (int c = 0; c < channels; ++c) {
      const float* re = spec + (static_cast<std::size_t>(s) * channels * 2 + 2 * c) * plane;
      const float* im = re + plane;
      std::fill(ola.begin(), ola.end(), 0.f);
      for (int k = 0; k < T; ++k) {
        for (int f = 0; f < kFreqs; ++f)
          bins[f] = {re[static_cast<std::size_t>(f) * T + k], im[static_cast<std::size_t>(f) * T + k]};
        bins[kFreqs] = 0.f;                         // Nyquist = 0 (demucs lo rellena con ceros)
        fft_.inverse(bins.data(), frame.data());
        float* dst = ola.data() + (k + 2) * kHop;
        for (int n = 0; n < kNfft; ++n) dst[n] += frame[n] * scale * window_[n];
      }
      const std::size_t o = (static_cast<std::size_t>(s) * channels + c) * length;
      for (int i = 0; i < length; ++i) out[o + i] = ola[base + i] / env[base + i] + wave[o + i];
    }
  }
}

}  // namespace openstems
