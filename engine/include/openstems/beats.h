// Pulsos y tiempos fuertes con Beat This! (CPJKU, MIT), mismo cálculo que beat_this 0.1
// (commit b95c8ab) con el posproceso «minimal»:
//   mono 22 050 Hz -> log-mel [T][128] a 50 cuadros/s -> red ONNX por fragmentos de 1500
//   cuadros (borde 6, «keep_first») -> logits -> máximos locales ±3 cuadros con logit > 0
//   -> picos vecinos fundidos -> tiempos fuertes llevados al pulso más cercano.
#pragma once

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace openstems {

constexpr int kBeatRate = 22050;
constexpr int kBeatMels = 128;
constexpr int kBeatFps = 50;  // salto de 441 muestras

struct BeatGrid {
  std::vector<double> beats;      // segundos
  std::vector<double> downbeats;  // segundos; cada uno coincide con un pulso
};

// Log-mel de Beat This! (torchaudio MelSpectrogram: n_fft 1024, salto 441, Hann, center
// con reflejo, magnitud / sqrt(1024), 128 bandas Slaney 30–11 000 Hz; log1p(1000·mel)).
// Devuelve [frames][128] con frames = 1 + n / 441.
std::vector<float> beat_log_mel(const float* mono, int64_t n, int* frames);

// Logits a pulsos (posproceso «minimal»). beat y down tienen `frames` valores.
BeatGrid beat_peaks(const float* beat, const float* down, int frames);

class BeatTracker {
 public:
  // threads <= 0: los que decida ONNX Runtime.
  BeatTracker(const std::string& model_path, int threads);
  ~BeatTracker();

  // Logits de pulso y tiempo fuerte de una canción entera ([frames] cada uno).
  // progress (opcional) va de 0 a 1 según los fragmentos hechos.
  void logits(const float* spect, int frames, std::vector<float>& beat,
              std::vector<float>& down, float* progress = nullptr);

  // Todo junto: mono a 22 050 Hz -> pulsos.
  BeatGrid track(const float* mono, int64_t n, float* progress = nullptr);

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace openstems
