// Separación de un segmento fijo con HTDemucs: STFT -> ONNX Runtime -> iSTFT.
//
// separate():       un segmento de kSegment muestras estéreo a 44,1 kHz (7,8 s).
// separate_track(): una canción entera, igual que demucs.api.Separator con shifts=0:
//   normaliza con la media / desviación del canal mono, trocea con solape 0,25 y
//   ventana triangular, y entrega el resultado por tramos ya definitivos (streaming:
//   no guarda las fuentes de toda la canción en memoria).
//   Con workers > 1 hay varias sesiones de ONNX Runtime que separan trozos a la vez
//   (cada una con 'threads' hilos); se acumulan en orden, así que el resultado es idéntico.
//
//   mix  [kChannels][longitud]                       planar, la app remuestrea a 44,1 kHz
//   out  [sources()][kChannels][kSegment]            orden: drums, bass, other, vocals
//        (htdemucs_6s añade guitar, piano)

#pragma once

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "openstems/stft.h"

namespace openstems {

constexpr int kSampleRate = 44100;
constexpr int kSegment = 343980;
constexpr int kChannels = 2;
constexpr int kSources = 4;     // htdemucs; htdemucs_6s da 6 (ver Separator::sources)
constexpr int kMaxSources = 6;
constexpr int kStride = static_cast<int>(0.75 * kSegment);  // 257985, overlap 0,25 de demucs

// Recibe un tramo definitivo: block [sources()][kChannels][count], muestras [offset, offset+count).
using StemSink = std::function<void(const float* block, int64_t offset, int count)>;
// Fracción hecha (0..1); devolver false cancela separate_track.
using Progress = std::function<bool(double)>;

struct SeparatorTimings {
  double stft_ms = 0, model_ms = 0, istft_ms = 0;
};

class Separator {
 public:
  // threads <= 0: los que elija ONNX Runtime (por sesión). workers: sesiones en paralelo
  // (cada una ocupa ~650 MB de RAM con fp16w).
  explicit Separator(const std::string& model_path, int threads = 0, int workers = 1);
  ~Separator();
  Separator(const Separator&) = delete;
  Separator& operator=(const Separator&) = delete;

  // Fuentes que da el modelo (salida 'wave' [1, S, 2, L]): 4 en htdemucs, 6 en htdemucs_6s.
  int sources() const { return sources_; }

  // Lanza std::runtime_error si ONNX Runtime falla.
  void separate(const float* mix, float* out, SeparatorTimings* t = nullptr);

  // Calidad de separate_track. shifts >= 2: separa la canción 'shifts' veces desplazada
  // d = s·0,5 s / shifts muestras (s = 0..shifts-1; demucs los elige al azar) y promedia.
  // Con shifts > 1 guarda las fuentes de toda la canción (~85 MB por minuto).
  // overlap: solape entre trozos (demucs: 0,25 por defecto). Admite 0..0,9.
  void set_quality(int shifts, float overlap);

  // Devuelve false si se canceló desde progress. Los tramos llegan en orden y sin huecos.
  bool separate_track(const float* mix, int64_t length, const StemSink& sink,
                      const Progress& progress = {});

 private:
  struct Ort;     // oculta onnxruntime_cxx_api.h del resto de la app
  struct Worker;  // una sesión con sus búferes
  void run(Worker& w, const float* mix, float* out, SeparatorTimings* t);
  // Una pasada de troceo + solape con la normalización dada.
  bool pass(const float* mix, int64_t length, float mean, float std, const StemSink& sink,
            const Progress& progress);

  std::unique_ptr<Ort> ort_;
  std::vector<std::unique_ptr<Worker>> workers_;
  std::vector<float> acc_, wsum_, weight_, emit_;  // para separate_track
  int sources_ = kSources;
  int shifts_ = 1;
  int stride_ = kStride;
};

}  // namespace openstems
