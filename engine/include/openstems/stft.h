// STFT / iSTFT idénticas a las de HTDemucs (demucs 4.1.0: HTDemucs._spec / _ispec).
//
// El ONNX solo contiene la red; esto es lo que el motor hace antes y después:
//   mag  = Stft::forward(mix)            -> entrada "mag" del ONNX
//   out  = Stft::inverse(spec) + wave    -> fuentes separadas
//
// Disposición de los datos (float32, fila mayor, sin la dimensión de lote):
//   mix   [C][L]
//   mag   [C*2][F][T]      real/imag como canales (CaC): canal 2c = real, 2c+1 = imag
//   spec  [S][C*2][F][T]
//   wave  [S][C][L]
//   out   [S][C][L]
// con F = 2048, T = ceil(L / 1024).

#pragma once

#include <complex>
#include <cstddef>
#include <vector>

namespace openstems {

constexpr int kNfft = 4096;
constexpr int kHop = kNfft / 4;
constexpr int kFreqs = kNfft / 2;  // se descarta el bin de Nyquist, como en demucs

// FFT real de tamaño fijo kNfft (radix-2 sobre kNfft/2 puntos complejos).
class RealFft {
 public:
  RealFft();
  // in: kNfft muestras reales -> out: bins 0..kNfft/2 (kNfft/2 + 1 valores), sin normalizar.
  void forward(const float* in, std::complex<float>* out) const;
  // in: bins 0..kNfft/2 -> out: kNfft muestras reales, sin normalizar (suma pura).
  // Se ignora la parte imaginaria de los bins 0 y kNfft/2, como irfft.
  void inverse(const std::complex<float>* in, float* out) const;

 private:
  void fft(std::complex<float>* a) const;  // FFT compleja directa, kNfft/2 puntos, in situ
  std::vector<std::complex<float>> tw_;    // giros de la FFT de kNfft/2
  std::vector<std::complex<float>> split_; // e^{-2πik/N} para separar par/impar
  std::vector<int> rev_;                   // permutación bit-reversal
};

class Stft {
 public:
  Stft();

  static int frames(int length) { return (length + kHop - 1) / kHop; }

  // Requiere length > kNfft.
  void forward(const float* mix, int channels, int length, float* mag) const;
  void inverse(const float* spec, int sources, int channels, int length,
               const float* wave, float* out) const;

 private:
  RealFft fft_;
  std::vector<float> window_;  // Hann periódica
};

}  // namespace openstems
