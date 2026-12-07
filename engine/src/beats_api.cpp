// API C de pulsos: todas las pistas -> mono 22 050 Hz -> Beat This! -> beats.json.
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <stdexcept>
#include <string>
#include <vector>

#include "api_util.h"
#include "openstems/beats.h"
#include "openstems/openstems_c.h"
#include "openstems/resample.h"

using namespace openstems;
using namespace openstems::api;

namespace {

void times(std::string& js, const std::vector<double>& v) {
  char num[32];
  js += '[';
  for (size_t i = 0; i < v.size(); ++i) {
    std::snprintf(num, sizeof num, i ? ",%.3f" : "%.3f", v[i]);
    js += num;
    if (i % 16 == 15) js += '\n';
  }
  js += ']';
}

}  // namespace

extern "C" int os_beats_detect(const char* stems_dir, const char* model_path,
                               const char* json_path, int threads, float* progress, char* err,
                               int err_len) {
  if (!stems_dir || !model_path || !json_path) {
    set_err(err, err_len, "ruta NULL");
    return OS_ERR_ARGS;
  }
  if (progress) *progress = 0;
  std::vector<float> mono;
  int rate = 0;
  try {
    // La red se entrenó con mezclas completas: se suman todas las pistas que haya.
    const std::string e =
        stems_mono(stems_dir, {"vocals", "drums", "bass", "other"}, true, mono, rate);
    if (!e.empty()) { set_err(err, err_len, e); return OS_ERR_IO; }
  } catch (const std::exception& ex) {
    set_err(err, err_len, ex.what());
    return OS_ERR_IO;
  }
  const double length = mono.size() / double(rate);

  std::unique_ptr<BeatTracker> tracker;
  try {
    tracker = std::make_unique<BeatTracker>(model_path, threads);
  } catch (const std::exception& ex) {
    set_err(err, err_len, ex.what());
    return OS_ERR_MODEL;
  }

  BeatGrid g;
  try {
    if (rate != kBeatRate) {
      const Resampler rs(rate, kBeatRate);
      std::vector<float> r(static_cast<size_t>(rs.out_length(int64_t(mono.size()))));
      rs.process(mono.data(), int64_t(mono.size()), r.data());
      mono.swap(r);
    }
    g = tracker->track(mono.data(), int64_t(mono.size()), progress);
  } catch (const std::exception& ex) {
    set_err(err, err_len, ex.what());
    return OS_ERR_RUN;
  }

  double bpm = 0;
  if (g.beats.size() > 1) {
    std::vector<double> d(g.beats.size() - 1);
    for (size_t i = 0; i + 1 < g.beats.size(); ++i) d[i] = g.beats[i + 1] - g.beats[i];
    // Los pulsos caen en cuadros de 20 ms: la mediana sola salta entre 0,28 y 0,30 s.
    // Media de los intervalos a ±15 % de la mediana (sin huecos ni pulsos dobles).
    std::vector<double> s = d;
    std::nth_element(s.begin(), s.begin() + s.size() / 2, s.end());
    const double med = s[s.size() / 2];
    double sum = 0;
    int n = 0;
    for (double x : d) {
      if (std::abs(x - med) <= 0.15 * med) { sum += x; ++n; }
    }
    if (n > 0 && sum > 0) bpm = 60.0 * n / sum;
  }

  std::string js = "{\"version\":1";
  char num[64];
  std::snprintf(num, sizeof num, ",\"length\":%.3f,\"bpm\":%.2f,\n\"beats\":", length, bpm);
  js += num;
  times(js, g.beats);
  js += ",\n\"downbeats\":";
  times(js, g.downbeats);
  js += "}\n";
  if (!write_atomic(json_path, js)) {
    set_err(err, err_len, std::string("no se pudo escribir ") + json_path);
    return OS_ERR_IO;
  }
  if (progress) *progress = 1;
  set_err(err, err_len, "");
  return OS_OK;
}
