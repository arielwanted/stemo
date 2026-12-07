// API C de acordes: bajo + otros -> mono -> Chordino -> chords.json.
#include <cstdio>
#include <string>
#include <vector>

#include "api_util.h"
#include "openstems/chords.h"
#include "openstems/openstems_c.h"

using namespace openstems;
using namespace openstems::api;

extern "C" int os_chords_detect(const char* stems_dir, const char* json_path, float* progress,
                                char* err, int err_len) {
  if (!stems_dir || !json_path) { set_err(err, err_len, "ruta NULL"); return OS_ERR_ARGS; }
  if (progress) *progress = 0;
  try {
    std::vector<float> mono;
    int rate = 0;
    const std::string e = stems_mono(stems_dir, {"bass", "other"}, false, mono, rate);
    if (!e.empty()) { set_err(err, err_len, e); return OS_ERR_IO; }
    const auto ev = detect_chords(mono.data(), mono.size(), static_cast<float>(rate), progress);

    std::string js = "{\"version\":1,\"length\":";
    char num[32];
    std::snprintf(num, sizeof num, "%.3f", mono.size() / double(rate));
    js += num;
    js += ",\"chords\":[";
    for (size_t i = 0; i < ev.size(); ++i) {
      if (i) js += ',';
      std::snprintf(num, sizeof num, "%.3f", ev[i].time);
      js += "\n{\"t\":";
      js += num;
      js += ",\"label\":" + json_str(ev[i].label) + ",\"notes\":[";
      for (size_t k = 0; k < ev[i].notes.size(); ++k) {
        if (k) js += ',';
        js += std::to_string(ev[i].notes[k]);
      }
      js += "]}";
    }
    js += "\n]}\n";

    if (!write_atomic(json_path, js)) {
      set_err(err, err_len, std::string("no se pudo escribir ") + json_path);
      return OS_ERR_IO;
    }
    if (progress) *progress = 1;
    set_err(err, err_len, "");
    return OS_OK;
  } catch (const std::exception& ex) {
    set_err(err, err_len, ex.what());
    return OS_ERR_IO;
  }
}
