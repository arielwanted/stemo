// Acordes con Chordino (third_party/nnls-chroma, GPL-2.0+) alojado como plugin Vamp enlazado
// estáticamente: PluginInputDomainAdapter (Vamp SDK, tipo MIT) hace la ventana Hann y la FFT
// que el plugin pide (bloques de 16384 muestras, paso 2048).
#include "openstems/chords.h"

#include <algorithm>
#include <cmath>
#include <map>
#include <memory>

#include <vamp-hostsdk/PluginInputDomainAdapter.h>

#include "Chordino.h"

namespace openstems {

using Vamp::Plugin;
using Vamp::RealTime;
using Vamp::HostExt::PluginInputDomainAdapter;

namespace {

int output_index(const Plugin& p, const char* id) {
  const auto outs = p.getOutputDescriptors();
  for (size_t i = 0; i < outs.size(); ++i)
    if (outs[i].identifier == id) return static_cast<int>(i);
  return -1;
}

}  // namespace

std::vector<ChordEvent> detect_chords(const float* mono, size_t frames, float rate,
                                      float* progress) {
  std::vector<ChordEvent> out;
  if (!mono || frames == 0 || rate <= 0) return out;

  // El adaptador se queda con el plugin y lo borra.
  PluginInputDomainAdapter plugin(new Chordino(rate));
  plugin.setWindowType(PluginInputDomainAdapter::HanningWindow);
  const size_t block = plugin.getPreferredBlockSize();  // 16384
  const size_t step = plugin.getPreferredStepSize();    // 2048
  if (!plugin.initialise(1, step, block)) return out;
  const int out_chords = output_index(plugin, "simplechord");
  const int out_notes = output_index(plugin, "chordnotes");
  if (out_chords < 0) return out;

  // Chordino solo emite al final (Viterbi sobre toda la canción); process() acumula el espectro.
  std::vector<float> buf(block);
  for (size_t pos = 0; pos < frames; pos += step) {
    const size_t n = std::min(block, frames - pos);
    std::copy(mono + pos, mono + pos + n, buf.begin());
    std::fill(buf.begin() + n, buf.end(), 0.0f);
    const float* chans[1] = {buf.data()};
    plugin.process(chans, RealTime::frame2RealTime(static_cast<long>(pos),
                                                   static_cast<unsigned>(rate)));
    if (progress) *progress = 0.9f * static_cast<float>(pos) / static_cast<float>(frames);
  }
  Plugin::FeatureSet fs = plugin.getRemainingFeatures();

  // Notas agrupadas por instante de inicio (cada nota es un Feature aparte).
  std::map<long long, std::vector<int>> notes_at;
  if (out_notes >= 0) {
    for (const auto& f : fs[out_notes]) {
      if (f.values.empty()) continue;
      const long long key = std::llround(f.timestamp.sec * 1000000.0 + f.timestamp.nsec / 1000.0);
      notes_at[key].push_back(static_cast<int>(std::lround(f.values[0])));
    }
  }
  for (const auto& f : fs[out_chords]) {
    const double t = f.timestamp.sec + f.timestamp.nsec * 1e-9;
    if (!out.empty() && out.back().label == f.label) continue;  // sin repetidos seguidos
    ChordEvent ev;
    ev.time = std::max(0.0, t);
    ev.label = f.label;
    const long long key = std::llround(f.timestamp.sec * 1000000.0 + f.timestamp.nsec / 1000.0);
    auto it = notes_at.find(key);
    if (it != notes_at.end() && ev.label != "N") {
      ev.notes = it->second;
      std::sort(ev.notes.begin(), ev.notes.end());
      ev.notes.erase(std::unique(ev.notes.begin(), ev.notes.end()), ev.notes.end());
    }
    out.push_back(std::move(ev));
  }
  if (progress) *progress = 1.0f;
  return out;
}

}  // namespace openstems
