#include "openstems/separator.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <chrono>
#include <cstdint>
#include <exception>
#include <stdexcept>
#include <thread>

#include <onnxruntime_cxx_api.h>

namespace openstems {

namespace {

constexpr int kFrames = (kSegment + kHop - 1) / kHop;  // 336
constexpr std::size_t kPlane = std::size_t{kFreqs} * kFrames;

template <class F>
double ms(F&& fn) {
  const auto t0 = std::chrono::steady_clock::now();
  fn();
  return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

}  // namespace

struct Separator::Ort {
  ::Ort::Env env{ORT_LOGGING_LEVEL_WARNING, "openstems"};
  ::Ort::MemoryInfo cpu = ::Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
};

struct Separator::Worker {
  ::Ort::Session session{nullptr};
  Stft stft;
  std::vector<float> mag = std::vector<float>(kChannels * 2 * kPlane);
  std::vector<float> spec, wave;  // tamaño según las fuentes del modelo
  std::vector<float> seg_in, seg_out;  // para separate_track
};

Separator::Separator(const std::string& model_path, int threads, int workers)
    : ort_(std::make_unique<Ort>()) {
  workers = std::max(workers, 1);
  try {
    ::Ort::SessionOptions so;
    if (threads > 0) so.SetIntraOpNumThreads(threads);
    so.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
    // Con mem pattern la RAM pico sube ~480 MB al repetir Run (canción entera); sin él,
    // misma velocidad. Quitar el arena lo empeora. Medido en test_track.
    so.DisableMemPattern();
    for (int i = 0; i < workers; ++i) {
      auto w = std::make_unique<Worker>();
      w->session = ::Ort::Session(ort_->env, model_path.c_str(), so);
      if (i == 0) {
        // Salida 1 = 'wave' [1, S, 2, L]: S fuentes.
        const auto shape = w->session.GetOutputTypeInfo(1).GetTensorTypeAndShapeInfo().GetShape();
        // El .ort sin optimizar deja simbólico (-1) el eje de canales: solo se exigen S y L.
        if (shape.size() != 4 || shape[1] < 1 || shape[1] > kMaxSources ||
            shape[3] != kSegment)
          throw std::runtime_error("el modelo no es HTDemucs (salida 'wave' inesperada)");
        sources_ = static_cast<int>(shape[1]);
      }
      w->spec.resize(std::size_t(sources_) * kChannels * 2 * kPlane);
      w->wave.resize(std::size_t(sources_) * kChannels * kSegment);
      workers_.push_back(std::move(w));
    }
  } catch (const ::Ort::Exception& e) {
    throw std::runtime_error(std::string("ONNX Runtime: ") + e.what());
  }
}

Separator::~Separator() = default;

void Separator::separate(const float* mix, float* out, SeparatorTimings* t) {
  run(*workers_[0], mix, out, t);
}

void Separator::run(Worker& w, const float* mix, float* out, SeparatorTimings* t) {
  SeparatorTimings local;
  local.stft_ms = ms([&] { w.stft.forward(mix, kChannels, kSegment, w.mag.data()); });

  const std::array<int64_t, 3> mix_shape{1, kChannels, kSegment};
  const std::array<int64_t, 4> mag_shape{1, kChannels * 2, kFreqs, kFrames};
  const std::array<int64_t, 5> spec_shape{1, sources_, kChannels * 2, kFreqs, kFrames};
  const std::array<int64_t, 4> wave_shape{1, sources_, kChannels, kSegment};
  auto& cpu = ort_->cpu;
  // ORT no escribe en las entradas: el const_cast solo satisface la firma de CreateTensor.
  std::array<::Ort::Value, 2> in{
      ::Ort::Value::CreateTensor<float>(cpu, const_cast<float*>(mix),
                                        std::size_t{kChannels} * kSegment, mix_shape.data(), 3),
      ::Ort::Value::CreateTensor<float>(cpu, w.mag.data(), w.mag.size(), mag_shape.data(), 4)};
  std::array<::Ort::Value, 2> outv{
      ::Ort::Value::CreateTensor<float>(cpu, w.spec.data(), w.spec.size(), spec_shape.data(), 5),
      ::Ort::Value::CreateTensor<float>(cpu, w.wave.data(), w.wave.size(), wave_shape.data(), 4)};
  const std::array<const char*, 2> in_names{"mix", "mag"}, out_names{"spec", "wave"};

  try {
    local.model_ms = ms([&] {
      w.session.Run(::Ort::RunOptions{nullptr}, in_names.data(), in.data(), in.size(),
                    out_names.data(), outv.data(), outv.size());
    });
  } catch (const ::Ort::Exception& e) {
    throw std::runtime_error(std::string("ONNX Runtime: ") + e.what());
  }

  local.istft_ms = ms([&] {
    w.stft.inverse(w.spec.data(), sources_, kChannels, kSegment, w.wave.data(), out);
  });
  if (t) *t = local;
}

// ---------------------------------------------------------------------------------------
// Canción entera: demucs.apply.apply_model(split=True, transition_power=1) precedido de la
// normalización de demucs.api.Separator.separate_tensor.
// ---------------------------------------------------------------------------------------
void Separator::set_quality(int shifts, float overlap) {
  shifts_ = std::max(shifts, 1);
  overlap = std::clamp(overlap, 0.0f, 0.9f);
  stride_ = static_cast<int>((1.0 - overlap) * kSegment);  // como apply_model
  emit_.clear();
}

bool Separator::separate_track(const float* mix, int64_t length, const StemSink& sink,
                               const Progress& progress) {
  const std::size_t kSC = std::size_t(sources_) * kChannels;
  if (length <= 0) return true;

  // Media y desviación (insesgada, como torch.std) del canal mono de la canción original.
  double sum = 0, sum2 = 0;
  for (int64_t i = 0; i < length; ++i) {
    double m = 0;
    for (int c = 0; c < kChannels; ++c) m += mix[c * length + i];
    m /= kChannels;
    sum += m;
    sum2 += m * m;
  }
  const double mean = sum / length;
  const double var = length > 1 ? (sum2 - sum * mean) / (length - 1) : 0.0;
  const float fmean = static_cast<float>(mean);
  const float fstd = static_cast<float>(std::sqrt(std::max(var, 0.0))) + 1e-8f;

  if (shifts_ <= 1) {
    if (!pass(mix, length, fmean, fstd, sink, progress)) return false;
    if (progress) progress(1.0);
    return true;
  }

  // demucs.apply_model con shifts: se antepone d ceros, se separa y se quita lo que sobra.
  const int max_shift = kSampleRate / 2;
  std::vector<float> out(kSC * std::size_t(length), 0.0f), shifted;
  for (int s = 0; s < shifts_; ++s) {
    const int64_t d = int64_t{s} * max_shift / shifts_;
    const float* in = mix;
    if (d > 0) {
      const int64_t n = length + d;
      shifted.assign(std::size_t{kChannels} * n, 0.0f);
      for (int c = 0; c < kChannels; ++c)
        std::copy(mix + c * length, mix + (c + 1) * length, shifted.data() + c * n + d);
      in = shifted.data();
    }
    const auto add = [&](const float* block, int64_t offset, int count) {
      for (std::size_t sc = 0; sc < kSC; ++sc) {
        float* o = out.data() + sc * length;
        const float* b = block + sc * count;
        for (int i = 0; i < count; ++i) {
          const int64_t j = offset + i - d;
          if (j >= 0 && j < length) o[j] += b[i];
        }
      }
    };
    const auto sub = [&](double p) { return !progress || progress((s + p) / shifts_); };
    if (!pass(in, length + d, fmean, fstd, add, sub)) return false;
  }
  shifted = {};

  // Se entrega el promedio por tramos, como en una sola pasada.
  const float inv = 1.0f / static_cast<float>(shifts_);
  constexpr int kBlock = kStride;
  std::vector<float> block(kSC * kBlock);
  for (int64_t off = 0; off < length; off += kBlock) {
    const int n = static_cast<int>(std::min<int64_t>(kBlock, length - off));
    for (std::size_t sc = 0; sc < kSC; ++sc)
      for (int i = 0; i < n; ++i) block[sc * n + i] = out[sc * length + off + i] * inv;
    sink(block.data(), off, n);
  }
  if (progress) progress(1.0);
  return true;
}

bool Separator::pass(const float* mix, int64_t length, float fmean, float fstd,
                     const StemSink& sink, const Progress& progress) {
  constexpr int S = kSegment;
  const std::size_t kSC = std::size_t(sources_) * kChannels;
  if (length <= 0) return true;
  if (weight_.empty()) {
    for (auto& w : workers_) {
      w->seg_in.resize(std::size_t{kChannels} * S);
      w->seg_out.resize(kSC * S);
    }
    acc_.resize(kSC * S);
    wsum_.resize(S);
    // Triángulo [1..S/2, S-S/2..1] / max, como en apply_model.
    weight_.resize(S);
    const float wmax = static_cast<float>(S / 2);
    for (int i = 0; i < S / 2; ++i) weight_[i] = static_cast<float>(i + 1) / wmax;
    for (int i = S / 2; i < S; ++i) weight_[i] = static_cast<float>(S - i) / wmax;
  }
  emit_.resize(kSC * std::size_t(stride_));
  const float inv_std = 1.0f / fstd;

  std::fill(acc_.begin(), acc_.end(), 0.0f);
  std::fill(wsum_.begin(), wsum_.end(), 0.0f);
  const int64_t chunks = (length + stride_ - 1) / stride_;

  // Trozo k: posición, longitud útil y relleno (TensorChunk.padded: centrado con audio
  // vecino real, ceros fuera de la canción).
  auto chunk = [&](int64_t k, int64_t& offset, int& len, int& delta) {
    offset = k * stride_;
    len = static_cast<int>(std::min<int64_t>(S, length - offset));
    delta = S - len;
  };
  auto prepare = [&](int64_t k, float* seg) {
    int64_t offset;
    int len, delta;
    chunk(k, offset, len, delta);
    const int64_t start = offset - delta / 2;
    for (int c = 0; c < kChannels; ++c) {
      const float* src = mix + c * length;
      float* dst = seg + std::size_t(c) * S;
      for (int i = 0; i < S; ++i) {
        const int64_t j = start + i;
        dst[i] = (j >= 0 && j < length) ? (src[j] - fmean) * inv_std : 0.0f;
      }
    }
  };

  const int64_t nw = static_cast<int64_t>(workers_.size());
  // acc_/wsum_ empiezan siempre en la muestra 'offset' del trozo actual.
  for (int64_t k0 = 0; k0 < chunks; k0 += nw) {
    if (progress && !progress(static_cast<double>(k0) / chunks)) return false;
    // Una tanda: cada sesión separa un trozo a la vez; luego se acumulan en orden.
    const int batch = static_cast<int>(std::min(nw, chunks - k0));
    std::vector<std::thread> pool;
    std::vector<std::exception_ptr> errors(batch);
    for (int b = 0; b < batch; ++b) {
      auto job = [&, b] {
        try {
          Worker& w = *workers_[b];
          prepare(k0 + b, w.seg_in.data());
          run(w, w.seg_in.data(), w.seg_out.data(), nullptr);
        } catch (...) {
          errors[b] = std::current_exception();
        }
      };
      if (b + 1 < batch) pool.emplace_back(job); else job();
    }
    for (auto& t : pool) t.join();
    for (auto& e : errors)
      if (e) std::rethrow_exception(e);
    // Una tanda tarda varios segundos: se vuelve a mirar si hay que cancelar.
    if (progress && !progress(static_cast<double>(k0 + batch) / chunks)) return false;

    for (int b = 0; b < batch; ++b) {
      const int64_t k = k0 + b;
      int64_t offset;
      int len, delta;
      chunk(k, offset, len, delta);
      // center_trim(out, len) y peso weight[:len] (sin centrar, como apply_model).
      const int trim = delta / 2;
      const float* seg_out = workers_[b]->seg_out.data();
      for (std::size_t sc = 0; sc < kSC; ++sc) {
        const float* o = seg_out + sc * S + trim;
        float* a = acc_.data() + sc * S;
        for (int i = 0; i < len; ++i) a[i] += weight_[i] * o[i];
      }
      for (int i = 0; i < len; ++i) wsum_[i] += weight_[i];

      // Lo anterior al siguiente trozo ya no cambia: se entrega y se desplaza el acumulador.
      const bool last = k + 1 == chunks;
      const int n = last ? len : stride_;
      for (std::size_t sc = 0; sc < kSC; ++sc) {
        const float* a = acc_.data() + sc * S;
        float* e = emit_.data() + sc * n;
        for (int i = 0; i < n; ++i) e[i] = a[i] / wsum_[i] * fstd + fmean;
      }
      sink(emit_.data(), offset, n);
      if (!last) {
        for (std::size_t sc = 0; sc < kSC; ++sc) {
          float* a = acc_.data() + sc * S;
          std::copy(a + stride_, a + S, a);
          std::fill(a + (S - stride_), a + S, 0.0f);
        }
        std::copy(wsum_.begin() + stride_, wsum_.end(), wsum_.begin());
        std::fill(wsum_.end() - stride_, wsum_.end(), 0.0f);
      }
    }
  }
  return true;
}

}  // namespace openstems
