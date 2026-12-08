// Mezclador de las pistas separadas (4, o 6 con guitarra y piano) o de una secuencia multipista: lee los WAV del motor (PCM 16 bits estéreo 44,1 kHz)
// proyectados en memoria (mmap: no ocupan RAM propia) y los mezcla en el hilo de audio.
//
// render() es lo único que corre en el hilo de audio: sin bloqueos ni reservas de memoria.
// El resto se llama desde cualquier hilo (todo el estado compartido es atómico).
// Ganancias, arranque, pausa y saltos van con rampas de 10 ms para que no haya chasquidos.
// Tempo y tono (SoundTouch) se aplican a la mezcla; con tempo 1 y tono 0 no se usa (sonido intacto).

#pragma once

#include <atomic>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace soundtouch { class SoundTouch; }

namespace openstems {

class Mixer {
 public:
  // Separadas: drums, bass, other, vocals y, si están las dos, guitar, piano.
  // Multipista: track01, track02… (hasta kMaxStems, sin huecos).
  static constexpr int kMaxStems = 32;
  static constexpr int kRate = 44100;

  Mixer();
  Mixer(const Mixer&) = delete;
  Mixer& operator=(const Mixer&) = delete;
  ~Mixer();

  // Si existe <dir>/track01.wav abre la secuencia multipista; si no, drums.wav, bass.wav, other.wav,
  // vocals.wav y, si existen las dos, guitar.wav y piano.wav. Las pistas pueden durar distinto:
  // la canción dura lo que la más larga.
  bool open(const std::string& dir, std::string& err);
  int64_t length() const { return len_; }
  int stems() const { return count_; }  // 4, 6 o las de la secuencia (0 si no está abierto)

  // Hilo de audio: escribe frames estéreo intercalados en out.
  void render(float* out, int frames);

  void play();        // desde el final, vuelve al principio (o al inicio del bucle)
  void pause();       // baja en 10 ms y se para
  void stop_now();    // sin rampa (el dispositivo de salida ya no está)
  bool playing() const { return state_.load() != kStopped; }
  bool stopped() const { return state_.load() == kStopped; }

  void seek(int64_t frame);
  int64_t position() const { return pos_.load(); }
  // Posición de hace [out_frames] de salida (lo que suena por el altavoz); respeta el bucle.
  int64_t position_behind(int64_t out_frames) const;
  void set_gain(int stem, float gain);  // 0 = silencio, 1 = original, hasta 2
  // Salida dividida (directo): cada pista se pasa a mono y va a la izquierda (auriculares) y a la
  // derecha (público) con ganancias propias, que sustituyen a set_gain. El metrónomo solo suena a la izquierda.
  void set_split(bool on) { split_req_ = on; }
  void set_split_gain(int stem, float left, float right);  // 0..2
  // Aplica ya las ganancias pedidas, sin rampa. Solo sin sonido (al exportar y al arrancar).
  void snap_gains();
  void set_loop(int64_t start, int64_t end);  // end <= start: sin bucle
  float take_level(int stem);  // pico desde la última lectura (0..)
  // Forma de onda para dibujar: pico |muestra| (0..1) de n bloques iguales de la pista.
  // Solo lee los WAV: vale desde cualquier hilo mientras el Mixer siga abierto.
  bool waveform(int stem, float* out, int n) const;
  void set_tempo(float tempo);      // velocidad sin cambiar el tono: kMinTempo..kMaxTempo (1 = original)
  void set_pitch(float semitones);  // transporte sin cambiar la velocidad: ±kMaxPitch semitonos

  // Metrónomo: clics en los pulsos (segundos de la canción; accent = primer pulso del compás).
  // El clic se suma después de SoundTouch: no cambia con el tono y sigue a la velocidad.
  void set_clicks(const double* seconds, const uint8_t* accent, int n);
  void set_click_gain(float gain) { click_gain_ = gain < 0 ? 0.0f : gain > 2 ? 2.0f : gain; }  // 0 = apagado

  static constexpr float kMinTempo = 0.5f, kMaxTempo = 1.5f, kMaxPitch = 12.0f;

 private:
  enum { kStopped = 0, kPlaying = 1, kFadingOut = 2 };
  struct Stem {
    void* map = nullptr;
    std::size_t map_len = 0;
    const int16_t* data = nullptr;  // estéreo intercalado
    int64_t frames = 0;
    std::atomic<float> target{1.0f};
    float gain = 1.0f;  // actual (solo el hilo de audio)
    std::atomic<float> target_l{1.0f}, target_r{1.0f};  // salida dividida
    float gain_l = 1.0f, gain_r = 1.0f;
    std::atomic<float> peak{0.0f};
  };
  void close();
  void render_music(float* out, int frames);
  void render_clicks(float* out, int frames, int64_t p0, int64_t p1);
  void start_click(bool accent);
  int mix_source(float* buf, int n);  // pistas -> mezcla desde src_pos_; < n al final
  int produce(float* buf, int n);     // mezcla (con o sin SoundTouch)
  void resync(int64_t frame);         // vacía SoundTouch y sigue desde frame
  int64_t heard_position() const;     // src_pos_ menos lo que aún está dentro de SoundTouch

  Stem st_[kMaxStems];
  int count_ = 0;
  int64_t len_ = 0;
  std::atomic<int64_t> pos_{0}, seek_req_{-1}, loop_a_{0}, loop_b_{0};
  std::atomic<int> state_{kStopped};
  std::atomic<bool> split_req_{false};
  float split_ = 0.0f;  // 0 = estéreo normal, 1 = dividida (solo el hilo de audio)
  std::atomic<float> tempo_req_{1.0f}, pitch_req_{0.0f};

  // Solo el hilo de audio:
  float env_ = 0.0f;     // envolvente de salida: arranque, pausa, salto, cambio de modo
  float loop_env_ = 1.0f;  // bajada corta en la mezcla al saltar de B a A
  bool loop_jump_ = false;
  bool running_ = false;   // false: al arrancar se resincroniza desde pos_
  int64_t src_pos_ = 0;    // siguiente frame de las pistas que se mezcla
  bool src_end_ = false;
  bool stretching_ = false;
  float tempo_ = 1.0f, pitch_ = 0.0f;  // aplicados
  std::unique_ptr<soundtouch::SoundTouch> stretch_;
  static constexpr int kChunk = 256;
  float scratch_[2 * kChunk];

  // Pulsos: los reemplaza set_clicks; el hilo de audio solo los lee si consigue clicks_busy_ (si no, se
  // salta ese bloque: nunca espera).
  std::vector<int64_t> click_at_;  // frames, ordenados
  std::vector<uint8_t> click_accent_;
  std::atomic<bool> clicks_busy_{false};
  std::atomic<float> click_gain_{0.0f};
  // Voz del clic (solo el hilo de audio):
  int click_left_ = 0;  // frames que le quedan al clic que suena
  float click_w_ = 0.0f, click_ph_ = 0.0f, click_amp_ = 0.0f, click_decay_ = 1.0f, click_top_ = 1.0f;
};

}  // namespace openstems
