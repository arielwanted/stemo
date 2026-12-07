// Pulsos (Beat This!) frente a la referencia de models/export/make_beats_ref.py.
//   test_beats MODELO.onnx DIR_REF NOMBRE [hilos]
//   test_beats --capi MODELO DIR_REF NOMBRE TMPDIR [hilos]
// con NOMBRE = small0 | final0 (elige beat_<n>.f32, beats_<n>.txt…). La primera forma comprueba
// por separado el log-mel, la red troceada, el posproceso y la cadena entera; --capi escribe la
// canción como TMPDIR/drums.wav a 44,1 kHz y la pasa por os_beats_detect (remuestreo + json).
#include <chrono>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <string>
#include <vector>

#include "openstems/beats.h"
#include "openstems/openstems_c.h"
#include "openstems/resample.h"

using namespace openstems;

namespace {

std::vector<float> load_f32(const std::string& path) {
  std::ifstream f(path, std::ios::binary | std::ios::ate);
  if (!f) { std::fprintf(stderr, "falta %s\n", path.c_str()); std::exit(2); }
  std::vector<float> v(static_cast<size_t>(f.tellg()) / sizeof(float));
  f.seekg(0);
  f.read(reinterpret_cast<char*>(v.data()), v.size() * sizeof(float));
  return v;
}

std::vector<double> load_txt(const std::string& path) {
  std::ifstream f(path);
  if (!f) { std::fprintf(stderr, "falta %s\n", path.c_str()); std::exit(2); }
  std::vector<double> v;
  double x;
  while (f >> x) v.push_back(x);
  return v;
}

float max_diff(const std::vector<float>& a, const std::vector<float>& b) {
  if (a.size() != b.size()) return INFINITY;
  float m = 0;
  for (size_t i = 0; i < a.size(); ++i) m = std::max(m, std::abs(a[i] - b[i]));
  return m;
}

// F-measure de pulsos con tolerancia ±70 ms (la de la evaluación habitual).
double fmeasure(const std::vector<double>& ref, const std::vector<double>& est) {
  if (ref.empty() && est.empty()) return 1;
  std::vector<bool> used(est.size());
  int hit = 0;
  for (double r : ref) {
    for (size_t j = 0; j < est.size(); ++j) {
      if (!used[j] && std::abs(est[j] - r) <= 0.07) { used[j] = true; ++hit; break; }
    }
  }
  const double p = est.empty() ? 0 : double(hit) / est.size();
  const double rc = ref.empty() ? 0 : double(hit) / ref.size();
  return p + rc > 0 ? 2 * p * rc / (p + rc) : 0;
}

bool same_times(const std::vector<double>& ref, const std::vector<double>& got) {
  if (ref.size() != got.size()) return false;
  for (size_t i = 0; i < ref.size(); ++i)
    if (std::abs(ref[i] - got[i]) > 1e-3) return false;
  return true;
}

void write_wav16(const std::string& path, const std::vector<float>& x, int rate) {
  FILE* f = std::fopen(path.c_str(), "wb");
  if (!f) { std::fprintf(stderr, "no se pudo crear %s\n", path.c_str()); std::exit(2); }
  auto u32 = [&](uint32_t v) { std::fwrite(&v, 4, 1, f); };
  auto u16 = [&](uint16_t v) { std::fwrite(&v, 2, 1, f); };
  const uint32_t bytes = static_cast<uint32_t>(x.size() * 2);
  std::fwrite("RIFF", 1, 4, f); u32(36 + bytes); std::fwrite("WAVEfmt ", 1, 8, f);
  u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16);
  std::fwrite("data", 1, 4, f); u32(bytes);
  for (float v : x) {
    const int16_t s = static_cast<int16_t>(std::lrint(std::max(-1.0f, std::min(1.0f, v)) * 32767));
    std::fwrite(&s, 2, 1, f);
  }
  std::fclose(f);
}

// Números de la lista "key":[...] de un json escrito por os_beats_detect.
std::vector<double> json_list(const std::string& js, const std::string& key) {
  std::vector<double> v;
  size_t i = js.find("\"" + key + "\":[");
  if (i == std::string::npos) return v;
  i = js.find('[', i) + 1;
  const size_t end = js.find(']', i);
  while (i < end) {
    char* stop = nullptr;
    const double x = std::strtod(js.c_str() + i, &stop);
    if (stop == js.c_str() + i) { ++i; continue; }
    v.push_back(x);
    i = size_t(stop - js.c_str());
  }
  return v;
}

double secs(std::chrono::steady_clock::time_point a) {
  return std::chrono::duration<double>(std::chrono::steady_clock::now() - a).count();
}

}  // namespace

int run_capi(int argc, char** argv) {
  if (argc < 6) return 2;
  const std::string model = argv[2], dir = argv[3], name = argv[4], tmp = argv[5];
  const int threads = argc > 6 ? std::atoi(argv[6]) : 4;
  const auto sig = load_f32(dir + "/sig.f32");
  const Resampler up(kBeatRate, 44100);
  std::vector<float> x(size_t(up.out_length(int64_t(sig.size()))));
  up.process(sig.data(), int64_t(sig.size()), x.data());
  for (float& v : x) v *= 0.9f;  // margen para el WAV de 16 bits
  write_wav16(tmp + "/drums.wav", x, 44100);
  const std::string json = tmp + "/beats.json";
  char err[256] = "";
  float progress = 0;
  const auto t0 = std::chrono::steady_clock::now();
  const int rc =
      os_beats_detect(tmp.c_str(), model.c_str(), json.c_str(), threads, &progress, err, sizeof err);
  if (rc != OS_OK) { std::fprintf(stderr, "os_beats_detect: %d %s\n", rc, err); return 1; }
  std::ifstream f(json);
  const std::string js((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
  const auto beats = json_list(js, "beats"), downs = json_list(js, "downbeats");
  const double fb = fmeasure(load_txt(dir + "/beats_" + name + ".txt"), beats);
  const double fd = fmeasure(load_txt(dir + "/downs_" + name + ".txt"), downs);
  const bool ok = fb > 0.98 && fd > 0.95 && progress == 1.0f &&
                  js.find("\"bpm\":") != std::string::npos;
  std::printf("[%s] API C: %zu pulsos (F %.3f), %zu tiempos fuertes (F %.3f) en %.2f s\n",
              ok ? "OK" : "FALLO", beats.size(), fb, downs.size(), fd, secs(t0));
  // Sin pistas: error claro, sin json.
  const std::string empty = tmp + "/vacio";
  const int rc2 = os_beats_detect(empty.c_str(), model.c_str(), (empty + ".json").c_str(), threads,
                                  nullptr, err, sizeof err);
  const bool ok2 = rc2 == OS_ERR_IO && std::string(err).find("no hay pistas") != std::string::npos;
  std::printf("[%s] sin pistas: %d «%s»\n", ok2 ? "OK" : "FALLO", rc2, err);
  return ok && ok2 ? 0 : 1;
}

int main(int argc, char** argv) {
  if (argc > 1 && std::string(argv[1]) == "--capi") return run_capi(argc, argv);
  if (argc < 4) {
    std::fprintf(stderr, "uso: %s MODELO.onnx DIR_REF small0|final0 [hilos]\n", argv[0]);
    return 2;
  }
  const std::string dir = argv[2], name = argv[3];
  const int threads = argc > 4 ? std::atoi(argv[4]) : 4;
  int fails = 0;

  const auto sig = load_f32(dir + "/sig.f32");
  const auto ref_spect = load_f32(dir + "/spect.f32");
  const auto ref_beat = load_f32(dir + "/beat_" + name + ".f32");
  const auto ref_down = load_f32(dir + "/down_" + name + ".f32");
  const auto ref_beats = load_txt(dir + "/beats_" + name + ".txt");
  const auto ref_downs = load_txt(dir + "/downs_" + name + ".txt");
  std::printf("%.1f s, %zu cuadros, %zu pulsos y %zu tiempos fuertes de referencia\n",
              sig.size() / double(kBeatRate), ref_beat.size(), ref_beats.size(), ref_downs.size());

  // 1. Log-mel.
  auto t0 = std::chrono::steady_clock::now();
  int frames = 0;
  const auto spect = beat_log_mel(sig.data(), int64_t(sig.size()), &frames);
  const float dm = max_diff(spect, ref_spect);
  const bool ok_mel = frames == int(ref_beat.size()) && dm < 2e-3f;
  std::printf("[%s] log-mel: %d cuadros, máx |Δ| %.2e (%.3f s)\n", ok_mel ? "OK" : "FALLO", frames,
              dm, secs(t0));
  fails += !ok_mel;

  // 2. Posproceso con los logits de referencia: debe dar exactamente lo mismo.
  const BeatGrid gp = beat_peaks(ref_beat.data(), ref_down.data(), int(ref_beat.size()));
  const bool ok_post = same_times(ref_beats, gp.beats) && same_times(ref_downs, gp.downbeats);
  std::printf("[%s] posproceso: %zu pulsos, %zu tiempos fuertes\n", ok_post ? "OK" : "FALLO",
              gp.beats.size(), gp.downbeats.size());
  fails += !ok_post;

  // 3. Red troceada sobre el log-mel de referencia.
  BeatTracker tracker(argv[1], threads);
  t0 = std::chrono::steady_clock::now();
  std::vector<float> beat, down;
  float progress = 0;
  tracker.logits(ref_spect.data(), int(ref_beat.size()), beat, down, &progress);
  const double t_net = secs(t0);
  const float db = std::max(max_diff(beat, ref_beat), max_diff(down, ref_down));
  const bool ok_net = db < 1e-2f && progress == 1.0f;
  std::printf("[%s] red: máx |Δ logit| %.2e (%.2f s, %d hilos)\n", ok_net ? "OK" : "FALLO", db,
              t_net, threads);
  fails += !ok_net;

  // 4. Todo junto desde el audio.
  t0 = std::chrono::steady_clock::now();
  const BeatGrid g = tracker.track(sig.data(), int64_t(sig.size()));
  const double fb = fmeasure(ref_beats, g.beats), fd = fmeasure(ref_downs, g.downbeats);
  const bool ok_all = fb > 0.99 && fd > 0.98;
  std::printf("[%s] completo: %zu pulsos (F %.3f), %zu tiempos fuertes (F %.3f) en %.2f s\n",
              ok_all ? "OK" : "FALLO", g.beats.size(), fb, g.downbeats.size(), fd, secs(t0));
  fails += !ok_all;

  std::printf("%s\n", fails ? "FALLO" : "TODO OK");
  return fails ? 1 : 0;
}
