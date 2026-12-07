// API C (lo que llamará Flutter): separa a WAV, relee y compara con PyTorch; prueba cancelar.
// Uso: test_capi MODELO DIR_REF DIR_SALIDA [hilos] [umbral_dB] [sesiones] [shifts] [solape] [MODELO_6S]
// Con MODELO_6S prueba también la cascada (os_refine_other) contra DIR_REF/cascade.f32.

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <sys/resource.h>
#include <fstream>
#include <string>
#include <thread>
#include <vector>

#include "openstems/openstems_c.h"

namespace {

constexpr int kSources = 4, kChannels = 2;

std::vector<char> read_file(const std::string& path) {
  std::ifstream f(path, std::ios::binary | std::ios::ate);
  if (!f) return {};
  std::vector<char> v(static_cast<std::size_t>(f.tellg()));
  f.seekg(0);
  f.read(v.data(), v.size());
  return v;
}

bool exists(const std::string& p) { return static_cast<bool>(std::ifstream(p)); }

// SNR de un WAV PCM16 estéreo (intercalado) frente a ref [2][L]; -1 si el tamaño no cuadra.
double wav_snr(const std::string& path, const float* ref, int64_t L) {
  const auto w = read_file(path);
  if (w.size() != 44 + std::size_t(L) * kChannels * 2) return -1;
  const auto* pcm = reinterpret_cast<const int16_t*>(w.data() + 44);
  double sig = 0, e2 = 0;
  for (int c = 0; c < kChannels; ++c)
    for (int64_t i = 0; i < L; ++i) {
      const double r = ref[std::size_t(c) * L + i];
      const double g = pcm[i * kChannels + c] / 32767.0;
      sig += r * r;
      e2 += (g - r) * (g - r);
    }
  return 10 * std::log10(sig / std::max(e2, 1e-300));
}

}  // namespace

int main(int argc, char** argv) {
  std::setvbuf(stdout, nullptr, _IONBF, 0);  // si se cuelga en el teléfono, que se vea hasta dónde llegó
  if (argc < 4) {
    std::fprintf(stderr, "Uso: %s MODELO DIR_REF DIR_SALIDA [hilos] [umbral_dB] [sesiones] [shifts] [solape]\n", argv[0]);
    return 2;
  }
  const std::string model = argv[1], ref_dir = argv[2], out_dir = argv[3];
  const int threads = argc > 4 ? std::atoi(argv[4]) : 4;
  const double min_snr = argc > 5 ? std::atof(argv[5]) : 40.0;
  const int workers = argc > 6 ? std::atoi(argv[6]) : 1;
  const int shifts = argc > 7 ? std::atoi(argv[7]) : 1;
  const float overlap = argc > 8 ? static_cast<float>(std::atof(argv[8])) : 0.25f;
  std::printf("%s · %d hilos × %d sesiones · shifts %d · solape %.2f\n", os_version(), threads,
              workers, shifts, overlap);

  const auto mraw = read_file(ref_dir + "/mix.f32"), rraw = read_file(ref_dir + "/ref.f32");
  if (mraw.empty() || rraw.size() != mraw.size() * kSources) {
    std::fprintf(stderr, "Faltan o no cuadran mix.f32 / ref.f32 en %s\n", ref_dir.c_str());
    return 2;
  }
  const auto* mix = reinterpret_cast<const float*>(mraw.data());
  const auto* ref = reinterpret_cast<const float*>(rraw.data());
  const int64_t L = static_cast<int64_t>(mraw.size() / sizeof(float) / kChannels);

  char err[256];
  if (os_open("/no/existe.ort", threads, err, sizeof err) != nullptr || err[0] == '\0') {
    std::fprintf(stderr, "FALLO: abrir un modelo inexistente debería dar error\n");
    return 1;
  }
  os_engine* e = os_open_ex(model.c_str(), threads, workers, err, sizeof err);
  if (!e) {
    std::fprintf(stderr, "os_open: %s\n", err);
    return 1;
  }
  os_set_quality(e, shifts, overlap);
  std::filesystem::create_directories(out_dir);

  // 1) Separar entera, vigilando el progreso desde otro hilo.
  std::atomic<bool> running{true};
  std::atomic<int> polls{0};
  std::thread watcher([&] {
    while (running) {
      os_progress(e);
      ++polls;
      std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
  });
  const auto t0 = std::chrono::steady_clock::now();
  const int rc = os_separate_to_wav(e, mix, L, out_dir.c_str());
  const double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
  running = false;
  watcher.join();
  if (rc != OS_OK) {
    std::fprintf(stderr, "os_separate_to_wav=%d: %s\n", rc, os_last_error(e));
    return 1;
  }
  rusage ru{};
  getrusage(RUSAGE_SELF, &ru);
  std::printf("%.1f s de audio en %.1f s, progreso final %.2f (%d consultas), RAM pico %ld MB\n",
              double(L) / 44100, secs, os_progress(e), polls.load(), ru.ru_maxrss / 1024);

  static const char* names[kSources] = {"drums", "bass", "other", "vocals"};
  bool ok = os_progress(e) == 1.0;
  ok &= os_engine_sources(e) == kSources;
  for (int s = 0; s < kSources; ++s) {
    const double snr = wav_snr(out_dir + "/" + names[s] + ".wav",
                               ref + std::size_t(s) * kChannels * L, L);
    std::printf("  %-6s.wav SNR %.1f dB\n", names[s], snr);
    ok &= snr > min_snr;
  }

  // 2) Cancelar a mitad: debe devolver OS_CANCELLED y no dejar WAV.
  const std::string cdir = out_dir + "/cancel";
  std::filesystem::create_directories(cdir);
  std::atomic<bool> returned{false};
  std::thread canceller([&] {
    while (os_progress(e) <= 0.0 && !returned) std::this_thread::sleep_for(std::chrono::milliseconds(5));
    os_cancel(e);
  });
  const int rc2 = os_separate_to_wav(e, mix, L, cdir.c_str());
  returned = true;
  canceller.join();
  if (rc2 != OS_CANCELLED) std::printf("  error: %s\n", os_last_error(e));
  const bool left = exists(cdir + "/vocals.wav");
  std::printf("cancelar: rc=%d%s\n", rc2, left ? "  ¡quedaron WAV!" : ", sin restos");
  ok &= rc2 == OS_CANCELLED && !left;

  os_close(e);  // como la app: el motor de 4 pistas se cierra antes de abrir el de 6

  // 1b) Cascada de 6 pistas sobre other.wav.
  if (argc > 9) {
    const auto craw = read_file(ref_dir + "/cascade.f32");
    if (craw.size() != std::size_t(3) * kChannels * L * sizeof(float)) {
      std::fprintf(stderr, "Falta o no cuadra cascade.f32 en %s\n", ref_dir.c_str());
      return 2;
    }
    const auto* cref = reinterpret_cast<const float*>(craw.data());
    os_engine* e6 = os_open_ex(argv[9], threads, workers, err, sizeof err);
    if (!e6) {
      std::fprintf(stderr, "os_open 6s: %s\n", err);
      return 1;
    }
    ok &= os_engine_sources(e6) == 6;
    // Cancelar primero, en una copia: other.wav debe quedar igual y sin restos.
    const std::string c6 = out_dir + "/cancel6";
    std::filesystem::create_directories(c6);
    std::filesystem::copy_file(out_dir + "/other.wav", c6 + "/other.wav",
                               std::filesystem::copy_options::overwrite_existing);
    std::atomic<bool> returned6{false};
    std::thread canceller6([&] {
      while (os_progress(e6) <= 0.0 && !returned6) std::this_thread::sleep_for(std::chrono::milliseconds(5));
      os_cancel(e6);
    });
    const int rc6c = os_refine_other(e6, c6.c_str());
    returned6 = true;
    canceller6.join();
    if (rc6c != OS_CANCELLED) std::printf("  error: %s\n", os_last_error(e6));
    const bool intact = read_file(c6 + "/other.wav") == read_file(out_dir + "/other.wav");
    const bool rest6 = exists(c6 + "/guitar.wav") || exists(c6 + "/piano.wav") ||
                       exists(c6 + "/other.tmp.wav");
    std::printf("cascada cancelada: rc=%d%s%s\n", rc6c, intact ? ", other.wav intacto" : "  ¡other.wav cambió!",
                rest6 ? "  ¡quedaron WAV!" : ", sin restos");
    ok &= rc6c == OS_CANCELLED && intact && !rest6;

    const auto t6 = std::chrono::steady_clock::now();
    const int rc6 = os_refine_other(e6, out_dir.c_str());
    const double s6 = std::chrono::duration<double>(std::chrono::steady_clock::now() - t6).count();
    if (rc6 != OS_OK) {
      std::fprintf(stderr, "os_refine_other=%d: %s\n", rc6, os_last_error(e6));
      return 1;
    }
    rusage ru6{};
    getrusage(RUSAGE_SELF, &ru6);
    std::printf("cascada: %.1f s de audio en %.1f s, RAM pico %ld MB\n", double(L) / 44100, s6,
                ru6.ru_maxrss / 1024);
    static const char* n6[3] = {"guitar", "piano", "other"};
    for (int s = 0; s < 3; ++s) {
      const double snr = wav_snr(out_dir + "/" + n6[s] + ".wav",
                                 cref + std::size_t(s) * kChannels * L, L);
      std::printf("  %-6s.wav SNR %.1f dB (cascada)\n", n6[s], snr);
      ok &= snr > min_snr;
    }
    os_close(e6);
  }

  std::printf("%s\n", ok ? "OK" : "FALLO");
  return ok ? 0 : 1;
}
