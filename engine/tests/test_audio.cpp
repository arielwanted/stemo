// Carga de audio por la API C (os_audio_load) contra ffmpeg + torchaudio
// (datos de models/export/make_audio_ref.py). Busca el desfase (los decodificadores con pérdida
// pueden recortar o no el retardo del codificador) y mide el SNR ya alineado.
// Uso: test_audio DIR_REF [wav|all]   (escritorio: wav; Android: all)

#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "openstems/openstems_c.h"

#ifdef __ANDROID__
#include <dlfcn.h>
#endif

namespace {

std::vector<float> load_f32(const std::string& path) {
  std::ifstream f(path, std::ios::binary | std::ios::ate);
  if (!f) return {};
  std::vector<float> v(static_cast<std::size_t>(f.tellg()) / sizeof(float));
  f.seekg(0);
  f.read(reinterpret_cast<char*>(v.data()), v.size() * sizeof(float));
  return v;
}

long peak_rss_mb() {
  std::ifstream f("/proc/self/status");
  std::string line;
  while (std::getline(f, line))
    if (line.rfind("VmHWM:", 0) == 0) return std::atol(line.c_str() + 6) / 1024;
  return -1;
}

constexpr int kMaxLag = 2048;

// lag tal que out[i + lag] ~ ref[i], por correlación en una ventana de 2 s del canal izquierdo.
int find_lag(const float* out, int64_t n_out, const float* ref, int64_t n_ref) {
  const int64_t w = 2 * 44100;
  const int64_t s = n_ref > 8 * 44100 ? 5 * 44100 : kMaxLag;
  if (s + w + kMaxLag > n_ref || s + w + kMaxLag > n_out) return 0;
  double best = -1e300;
  int lag_best = 0;
  for (int lag = -kMaxLag; lag <= kMaxLag; ++lag) {
    double c = 0;
    for (int64_t i = s; i < s + w; ++i) c += double(ref[i]) * out[i + lag];
    if (c > best) {
      best = c;
      lag_best = lag;
    }
  }
  return lag_best;
}

}  // namespace

int main(int argc, char** argv) {
#ifdef __ANDROID__
  // Un ejecutable lanzado por adb no tiene hilos binder (una app sí): sin ellos MediaCodec
  // nunca recibe respuesta del servicio de códecs y se queda esperando.
  if (void* h = dlopen("libbinder_ndk.so", RTLD_NOW))
    if (auto f = reinterpret_cast<void (*)()>(dlsym(h, "ABinderProcess_startThreadPool"))) f();
#endif
  std::setvbuf(stdout, nullptr, _IOLBF, 0);
  const std::string dir = argc > 1 ? argv[1] : "models/weights/test/audio_ref";
  const std::string which = argc > 2 ? argv[2] : "all";

  char err[256];
  if (os_audio_load((dir + "/no_existe.mp3").c_str(), err, sizeof err) || !err[0]) {
    std::fprintf(stderr, "FALLO: un archivo que no existe debería dar error\n");
    return 1;
  }
  std::printf("archivo inexistente -> \"%s\" (bien)\n", err);

  std::ifstream list(dir + "/lista.txt");
  if (!list) {
    std::fprintf(stderr, "Falta %s/lista.txt (make_audio_ref.py)\n", dir.c_str());
    return 2;
  }
  bool ok = true;
  int tested = 0;
  std::string line;
  while (std::getline(list, line)) {
    std::istringstream ls(line);
    std::string file;
    double thr = 0;
    int lossy = 0;
    if (!(ls >> file >> thr >> lossy)) continue;
    const std::string ext = file.substr(file.rfind('.') + 1);
    if (which == "wav" && ext != "wav") continue;
    const std::string name = file.substr(0, file.rfind('.'));
    const auto ref = load_f32(dir + "/" + name + ".ref.f32");
    const int64_t n_ref = int64_t(ref.size()) / 2;

    const auto t0 = std::chrono::steady_clock::now();
    os_audio* a = os_audio_load((dir + "/" + file).c_str(), err, sizeof err);
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    if (!a) {
      std::printf("%-20s FALLO al cargar: %s\n", file.c_str(), err);
      ok = false;
      continue;
    }
    ++tested;
    const float* out = os_audio_data(a);
    const int64_t n_out = os_audio_length(a);
    const int lag = find_lag(out, n_out, ref.data(), n_ref);
    double s = 0, e = 0;
    for (int c = 0; c < 2; ++c)
      for (int64_t i = 0; i < n_ref; ++i) {
        const int64_t j = i + lag;
        if (j < 0 || j >= n_out) continue;
        const double r = ref[c * n_ref + i], d = out[c * n_out + j] - r;
        s += r * r;
        e += d * d;
      }
    const double snr = 10 * std::log10(s / (e + 1e-30));
    const bool pass = snr >= thr && (lossy ? std::abs(lag) < kMaxLag : (lag == 0 && n_out == n_ref));
    std::printf("%-20s %6d Hz %dc  %8lld muestras (ref %+lld)  desfase %+5d  SNR %6.1f dB  %6.0f ms  %s\n",
                file.c_str(), os_audio_source_rate(a), os_audio_source_channels(a), (long long)n_out,
                (long long)(n_out - n_ref), lag, snr, ms, pass ? "OK" : "FALLO");
    ok &= pass;
    os_audio_free(a);
  }
  std::printf("RAM pico %ld MB\n", peak_rss_mb());
  if (tested == 0) {
    std::fprintf(stderr, "No se probó ningún archivo\n");
    return 2;
  }
  std::printf(ok ? "OK\n" : "FALLO\n");
  return ok ? 0 : 1;
}
