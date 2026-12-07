// Carga de audio: decodificar un archivo y dejarlo como lo espera el modelo
// (estéreo, 44100 Hz, float32 planar [2][frames]), igual que demucs convert_audio:
// mono -> se repite en los dos canales; más de 2 canales -> los 2 primeros.

#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace openstems {

// Audio decodificado tal cual viene en el archivo.
struct PcmAudio {
  std::vector<float> interleaved;  // [frames][channels]
  int rate = 0;
  int channels = 0;
};

// Decodifica con lo que haya en la plataforma: en Android, MediaCodec del NDK (mp3, aac/m4a,
// flac, ogg/opus, wav...); en escritorio, solo WAV (para las pruebas). false + err si falla.
bool decode_file(const std::string& path, PcmAudio& out, std::string& err);

// Lector WAV propio (PCM 8/16/24/32 bits y float32, también WAVE_FORMAT_EXTENSIBLE).
bool decode_wav(const std::string& path, PcmAudio& out, std::string& err);

struct Audio44k {
  std::vector<float> planar;  // [2][frames]
  int64_t frames = 0;
  int source_rate = 0;
  int source_channels = 0;
};

// Duración máxima aceptada (la RAM de la separación crece con la canción).
constexpr double kMaxSeconds = 20 * 60;

bool load_audio(const std::string& path, Audio44k& out, std::string& err);

}  // namespace openstems
