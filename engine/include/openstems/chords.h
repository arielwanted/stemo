// Reconocimiento de acordes con Chordino (NNLS-Chroma, Matthias Mauch; GPL-2.0 o posterior):
// chroma por mínimos cuadrados no negativos + diccionario de acordes + HMM/Viterbi.
// Pensado para la mezcla SIN voz ni batería (bajo + otros), que da una armonía más limpia.
#pragma once
#include <cstddef>
#include <string>
#include <vector>

namespace openstems {

struct ChordEvent {
  double time = 0;           // segundos desde el inicio
  std::string label;         // p. ej. "C", "Am7", "G/B", "N" (sin acorde)
  std::vector<int> notes;    // notas MIDI del acorde (bajo incluido); vacío si "N"
};

// Analiza audio mono (cualquier frecuencia; el diccionario está pensado para 44,1 kHz).
// Cada evento dura hasta el siguiente. progress (0..1) se actualiza si no es nulo.
std::vector<ChordEvent> detect_chords(const float* mono, size_t frames, float rate,
                                      float* progress = nullptr);

}  // namespace openstems
