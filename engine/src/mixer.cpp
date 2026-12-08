#include "openstems/mixer.h"

#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <thread>

#include "SoundTouch.h"

namespace openstems {

namespace {

const char* const kNames[] = {"drums", "bass", "other", "vocals", "guitar", "piano"};
const int16_t kSilence[2] = {0, 0};  // lo que "suena" en una pista que ya acabó

std::string track_path(const std::string& dir, int i) {  // i desde 0 -> track01.wav
  const std::string n = std::to_string(i + 1);
  return dir + (n.size() < 2 ? "/track0" : "/track") + n + ".wav";
}

bool exists(const std::string& path) {
  struct stat sb {};
  return ::stat(path.c_str(), &sb) == 0;
}
constexpr int kRampFrames = Mixer::kRate / 100;   // 10 ms
constexpr float kRamp = 1.0f / kRampFrames;          // de 0 a 1 en 10 ms

uint32_t u32(const unsigned char* p) { return p[0] | p[1] << 8 | p[2] << 16 | uint32_t(p[3]) << 24; }
uint16_t u16(const unsigned char* p) { return static_cast<uint16_t>(p[0] | p[1] << 8); }

float approach(float cur, float target, float step) {
  return cur < target ? std::min(target, cur + step) : std::max(target, cur - step);
}

}  // namespace

Mixer::Mixer() : stretch_(std::make_unique<soundtouch::SoundTouch>()) {
  stretch_->setSampleRate(kRate);
  stretch_->setChannels(2);
  // Calienta los búferes internos (que no reserve memoria en el hilo de audio la primera vez).
  stretch_->setTempo(kMinTempo);
  stretch_->setPitchSemiTones(kMaxPitch);
  std::fill(scratch_, scratch_ + 2 * kChunk, 0.0f);
  for (int i = 0; i < 64; ++i) {
    stretch_->putSamples(scratch_, kChunk);
    stretch_->receiveSamples(scratch_, kChunk);
  }
  stretch_->setTempo(1.0);
  stretch_->setPitchSemiTones(0.0);
  stretch_->clear();
}

Mixer::~Mixer() { close(); }

void Mixer::close() {
  for (auto& s : st_) {
    if (s.map) munmap(s.map, s.map_len);
    s.map = nullptr;
    s.data = nullptr;
    s.frames = 0;
  }
  len_ = 0;
  count_ = 0;
}

bool Mixer::open(const std::string& dir, std::string& err) {
  close();
  const bool multi = exists(track_path(dir, 0));
  int n = 4;
  if (multi) {
    for (n = 1; n < kMaxStems && exists(track_path(dir, n)); ++n) {}
  } else if (exists(dir + "/guitar.wav") && exists(dir + "/piano.wav")) {
    n = 6;  // guitar y piano solo cuentan si están las dos (cascada completa)
  }
  for (int i = 0; i < n; ++i) {
    Stem& s = st_[i];
    const std::string path = multi ? track_path(dir, i) : dir + "/" + kNames[i] + ".wav";
    const int fd = ::open(path.c_str(), O_RDONLY | O_CLOEXEC);
    struct stat sb {};
    if (fd < 0 || fstat(fd, &sb) != 0 || sb.st_size < 44) {
      if (fd >= 0) ::close(fd);
      err = "no se puede abrir " + path;
      close();
      return false;
    }
    s.map_len = std::size_t(sb.st_size);
    s.map = mmap(nullptr, s.map_len, PROT_READ, MAP_PRIVATE, fd, 0);
    ::close(fd);
    if (s.map == MAP_FAILED) {
      s.map = nullptr;
      err = "no se puede leer " + path;
      close();
      return false;
    }
    madvise(s.map, s.map_len, MADV_SEQUENTIAL);
    // Busca "fmt " y "data"; exige lo que escribe el motor.
    const auto* b = static_cast<const unsigned char*>(s.map);
    bool fmt_ok = false;
    for (std::size_t off = 12; off + 8 <= s.map_len;) {
      const uint32_t size = u32(b + off + 4);
      if (!std::memcmp(b + off, "fmt ", 4) && off + 8 + 16 <= s.map_len) {
        const unsigned char* f = b + off + 8;
        fmt_ok = u16(f) == 1 && u16(f + 2) == 2 && u32(f + 4) == kRate && u16(f + 14) == 16;
      } else if (!std::memcmp(b + off, "data", 4)) {
        const std::size_t avail = std::min<std::size_t>(size, s.map_len - off - 8);
        s.data = reinterpret_cast<const int16_t*>(b + off + 8);
        s.frames = int64_t(avail / 4);
        break;
      }
      off += 8 + size + (size & 1);
    }
    if (std::memcmp(b, "RIFF", 4) || !fmt_ok || !s.data) {
      err = path + " no es un WAV de 16 bits estéreo a 44100 Hz";
      close();
      return false;
    }
    len_ = std::max(len_, s.frames);
  }
  count_ = n;
  pos_ = 0;
  state_ = kStopped;
  return true;
}

void Mixer::play() {
  if (!len_) return;
  const int64_t b = loop_b_.load(), a = loop_a_.load();
  if (pos_.load() >= (b > a ? b : len_)) seek(b > a ? a : 0);
  state_ = kPlaying;
}

void Mixer::pause() {
  int expected = kPlaying;
  state_.compare_exchange_strong(expected, kFadingOut);
}

void Mixer::stop_now() { state_ = kStopped; }

void Mixer::seek(int64_t frame) {
  frame = std::clamp<int64_t>(frame, 0, len_);
  seek_req_ = frame;
  if (stopped()) pos_ = frame;  // el hilo de audio puede no estar corriendo
}

void Mixer::set_gain(int stem, float gain) {
  if (stem >= 0 && stem < count_) st_[stem].target = std::clamp(gain, 0.0f, 2.0f);
}

void Mixer::snap_gains() {
  for (auto& s : st_) {
    s.gain = s.target.load();
    s.gain_l = s.target_l.load();
    s.gain_r = s.target_r.load();
  }
  split_ = split_req_.load() ? 1.0f : 0.0f;
}

void Mixer::set_split_gain(int stem, float left, float right) {
  if (stem < 0 || stem >= count_) return;
  st_[stem].target_l = std::clamp(left, 0.0f, 2.0f);
  st_[stem].target_r = std::clamp(right, 0.0f, 2.0f);
}

void Mixer::set_loop(int64_t start, int64_t end) {
  start = std::clamp<int64_t>(start, 0, len_);
  end = std::clamp<int64_t>(end, 0, len_);
  if (end <= start) start = end = 0;
  loop_b_ = 0;  // primero se desactiva: el hilo de audio nunca ve un bucle a medias raro
  loop_a_ = start;
  loop_b_ = end;
}

float Mixer::take_level(int stem) {
  return stem >= 0 && stem < count_ ? st_[stem].peak.exchange(0.0f) : 0.0f;
}

bool Mixer::waveform(int stem, float* out, int n) const {
  if (stem < 0 || stem >= count_ || !out || n <= 0 || len_ <= 0) return false;
  const int16_t* d = st_[stem].data;
  for (int b = 0; b < n; ++b) {
    const int64_t a = len_ * b / n, e = std::max(a + 1, len_ * (b + 1) / n);
    int peak = 0;
    for (int64_t i = 2 * a; i < 2 * std::min(e, st_[stem].frames); ++i) peak = std::max(peak, std::abs(int(d[i])));
    out[b] = float(peak) / 32768.0f;
  }
  return true;
}

void Mixer::set_tempo(float tempo) { tempo_req_ = std::clamp(tempo, kMinTempo, kMaxTempo); }
void Mixer::set_pitch(float semitones) { pitch_req_ = std::clamp(semitones, -kMaxPitch, kMaxPitch); }

// Mezcla n frames de las pistas desde src_pos_ (ganancias con rampa, picos, bucle A-B con una bajada de
// 10 ms antes de B). Devuelve menos de n al llegar al final.
int Mixer::mix_source(float* buf, int n) {
  const int64_t la = loop_a_.load(), lb = loop_b_.load();
  const bool loop = lb > la;
  const float scale = 1.0f / 32768.0f;
  float peak[kMaxStems] = {};
  const int ns = count_;
  int i = 0;
  for (; i < n; ++i) {
    if (loop) {
      if (!loop_jump_ && src_pos_ >= lb - kRampFrames) loop_jump_ = true;
      if (loop_jump_ && loop_env_ <= 0.0f) {
        src_pos_ = la;
        loop_jump_ = false;
      }
      if (src_pos_ >= lb) src_pos_ = la;  // bucle más corto que la rampa
    } else {
      loop_jump_ = false;
    }
    if (src_pos_ >= len_) break;
    loop_env_ = approach(loop_env_, loop_jump_ ? 0.0f : 1.0f, kRamp);
    split_ = approach(split_, split_req_.load(std::memory_order_relaxed) ? 1.0f : 0.0f, kRamp);
    float l = 0.0f, r = 0.0f;
    for (int s = 0; s < ns; ++s) {
      Stem& st = st_[s];
      st.gain = approach(st.gain, st.target.load(std::memory_order_relaxed), kRamp);
      const int16_t* p = src_pos_ < st.frames ? st.data + 2 * src_pos_ : kSilence;
      const float g = st.gain * scale;
      float sl = p[0] * g, sr = p[1] * g;
      st.gain_l = approach(st.gain_l, st.target_l.load(std::memory_order_relaxed), kRamp);
      st.gain_r = approach(st.gain_r, st.target_r.load(std::memory_order_relaxed), kRamp);
      if (split_ > 0.0f) {  // fundido de estéreo a dos monos independientes
        const float mono = (float(p[0]) + float(p[1])) * 0.5f * scale;
        sl += split_ * (mono * st.gain_l - sl);
        sr += split_ * (mono * st.gain_r - sr);
      }
      l += sl;
      r += sr;
      peak[s] = std::max(peak[s], std::max(std::fabs(sl), std::fabs(sr)));
    }
    buf[2 * i] = l * loop_env_;
    buf[2 * i + 1] = r * loop_env_;
    ++src_pos_;
  }
  for (int s = 0; s < ns; ++s)
    if (peak[s] > st_[s].peak.load(std::memory_order_relaxed)) st_[s].peak = peak[s];
  return i;
}

int Mixer::produce(float* buf, int n) {
  if (!stretching_) return mix_source(buf, n);
  while (int(stretch_->numSamples()) < n && !src_end_) {
    const int got = mix_source(scratch_, kChunk);
    if (got > 0) stretch_->putSamples(scratch_, uint32_t(got));
    if (got < kChunk) {
      src_end_ = true;
      stretch_->flush();  // saca lo que queda dentro
    }
  }
  return int(stretch_->receiveSamples(buf, uint32_t(n)));
}

void Mixer::resync(int64_t frame) {
  stretch_->clear();
  src_pos_ = std::clamp<int64_t>(frame, 0, len_);
  src_end_ = false;
  loop_jump_ = false;
  loop_env_ = 1.0f;
}

int64_t Mixer::heard_position() const {
  if (!stretching_) return src_pos_;
  // Lo que está dentro: entrada sin procesar + salida pendiente (que equivale a tempo veces más entrada).
  const double inside = double(stretch_->numUnprocessedSamples()) + double(stretch_->numSamples()) * tempo_;
  int64_t p = src_pos_ - int64_t(inside + 0.5);
  const int64_t la = loop_a_.load(), lb = loop_b_.load();
  if (lb > la && src_pos_ >= la && src_pos_ <= lb && p < la) p += lb - la;  // acaba de saltar de B a A
  return std::clamp<int64_t>(p, 0, len_);
}

int64_t Mixer::position_behind(int64_t out_frames) const {
  const int64_t pos = pos_.load();
  if (out_frames <= 0) return pos;
  int64_t p = pos - int64_t(double(out_frames) * tempo_req_.load(std::memory_order_relaxed) + 0.5);
  const int64_t la = loop_a_.load(), lb = loop_b_.load();
  if (lb > la && pos >= la && pos <= lb && p < la) p += lb - la;  // el altavoz aún va antes del salto B→A
  return std::clamp<int64_t>(p, 0, len_);
}

void Mixer::set_clicks(const double* seconds, const uint8_t* accent, int n) {
  // Ordenados (Beat This! ya los da así, pero por si acaso), conservando el acento.
  std::vector<std::pair<int64_t, uint8_t>> v;
  if (seconds && n > 0) {
    v.reserve(std::size_t(n));
    for (int i = 0; i < n; ++i)
      v.emplace_back(int64_t(std::llround(seconds[i] * kRate)), uint8_t(accent && accent[i] ? 1 : 0));
    std::stable_sort(v.begin(), v.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
  }
  std::vector<int64_t> at;
  std::vector<uint8_t> acc;
  at.reserve(v.size());
  acc.reserve(v.size());
  for (const auto& [t, a] : v) {
    at.push_back(t);
    acc.push_back(a);
  }
  while (clicks_busy_.exchange(true, std::memory_order_acquire)) std::this_thread::yield();
  click_at_.swap(at);
  click_accent_.swap(acc);
  clicks_busy_.store(false, std::memory_order_release);
  // Los vectores viejos se liberan aquí, fuera del hilo de audio.
}

void Mixer::start_click(bool accent) {
  constexpr float kPi = 3.14159265f;
  click_left_ = kRate * 50 / 1000;  // 50 ms
  click_w_ = 2.0f * kPi * (accent ? 1760.0f : 1320.0f) / kRate;
  click_ph_ = 0.0f;
  click_amp_ = (accent ? 1.1f : 0.8f) * click_gain_.load(std::memory_order_relaxed);
  click_top_ = accent ? 0.98f : 0.72f;  // topes distintos: el acento se nota también al máximo
  click_decay_ = std::exp(-1.0f / (0.015f * kRate));  // cae a 1/e en 15 ms
}

// Suma los clics: la salida de este bloque corresponde (aprox. lineal) a las posiciones p0..p1 de la canción.
void Mixer::render_clicks(float* out, int frames, int64_t p0, int64_t p1) {
  const float gain = click_gain_.load(std::memory_order_relaxed);
  if (gain <= 0.0f) {
    click_left_ = 0;
    return;
  }
  int starts[8];
  bool accents[8];
  int count = 0;
  if (p1 != p0 && !clicks_busy_.exchange(true, std::memory_order_acquire)) {
    const auto& at = click_at_;
    const int64_t la = loop_a_.load(), lb = loop_b_.load();
    auto add = [&](int64_t from, int64_t to, auto offset) {
      auto it = std::lower_bound(at.begin(), at.end(), from);
      for (; it != at.end() && *it < to && count < 8; ++it) {
        starts[count] = std::clamp(offset(*it), 0, frames - 1);
        accents[count] = click_accent_[std::size_t(it - at.begin())] != 0;
        ++count;
      }
    };
    const int64_t span = p1 - p0;
    if (span > 0 && span <= int64_t(frames) * 2) {
      add(p0, p1, [&](int64_t b) { return int((b - p0) * frames / span); });
    } else if (span < 0 && lb > la && p1 >= la) {  // salto del bucle de B a A dentro del bloque
      const double r = stretching_ ? double(tempo_) : 1.0;
      add(la, p1, [&](int64_t b) { return frames - 1 - int(double(p1 - b) / r); });
    }  // otro salto (seek): sin clics en este bloque
    clicks_busy_.store(false, std::memory_order_release);
  }
  const bool split = split_req_.load(std::memory_order_relaxed);
  int k = 0;
  for (int i = 0; i < frames; ++i) {
    while (k < count && starts[k] <= i) start_click(accents[k++]);
    if (click_left_ <= 0) {
      if (k >= count) break;
      continue;
    }
    // Recortado a propósito: con la misma altura de pico suena bastante más fuerte.
    const float s = std::clamp(std::sin(click_ph_) * click_amp_, -click_top_, click_top_);
    click_ph_ += click_w_;
    click_amp_ *= click_decay_;
    --click_left_;
    out[2 * i] = std::clamp(out[2 * i] + s, -1.0f, 1.0f);
    if (!split) out[2 * i + 1] = std::clamp(out[2 * i + 1] + s, -1.0f, 1.0f);  // dividida: el clic nunca va al público
  }
}

void Mixer::render(float* out, int frames) {
  const int64_t p0 = pos_.load();
  render_music(out, frames);
  render_clicks(out, frames, p0, pos_.load());
}

void Mixer::render_music(float* out, int frames) {
  std::fill(out, out + 2 * frames, 0.0f);
  int state = state_.load();
  if (state == kStopped || !len_) {
    env_ = 0.0f;
    running_ = false;
    return;
  }
  if (!running_) {  // arranque (o tras stop_now): seguir desde la posición publicada
    snap_gains();  // la envolvente sube desde 0: sin chasquido y sin colar nada al otro lado
    resync(pos_.load());
    running_ = true;
  }
  const float tempo = tempo_req_.load(std::memory_order_relaxed);
  const float pitch = pitch_req_.load(std::memory_order_relaxed);
  const bool want_stretch = std::fabs(tempo - 1.0f) > 1e-3f || std::fabs(pitch) > 1e-3f;
  if (stretching_ && want_stretch && (tempo != tempo_ || pitch != pitch_)) {
    stretch_->setTempo(tempo);  // dentro del modo SoundTouch los cambios son continuos
    stretch_->setPitchSemiTones(pitch);
    tempo_ = tempo;
    pitch_ = pitch;
  }

  int done = 0;
  while (done < frames) {
    const bool seek = seek_req_.load() >= 0;
    const bool mode_change = want_stretch != stretching_;
    const bool hold = seek || mode_change || state == kFadingOut;
    if (hold && env_ <= 0.0f) {
      if (state == kFadingOut) {
        const int64_t at = heard_position();
        resync(at);
        pos_ = at;
        state_ = kStopped;
        running_ = false;
        return;
      }
      int64_t to = heard_position();
      if (seek) to = seek_req_.exchange(-1);
      if (mode_change) {
        stretching_ = want_stretch;
        stretch_->setTempo(tempo);
        stretch_->setPitchSemiTones(pitch);
        tempo_ = tempo;
        pitch_ = pitch;
      }
      resync(to);
      continue;
    }
    int n = frames - done;
    if (hold) n = std::min(n, std::max(1, int(std::ceil(env_ / kRamp))));
    float* o = out + 2 * done;
    const int got = produce(o, n);
    const float target = hold ? 0.0f : 1.0f;
    for (int i = 0; i < got; ++i) {
      env_ = approach(env_, target, kRamp);
      o[2 * i] *= env_;
      o[2 * i + 1] *= env_;
    }
    done += got;
    if (got < n) {  // final de la canción
      std::fill(out + 2 * done, out + 2 * frames, 0.0f);
      resync(len_);
      pos_ = len_;
      env_ = 0.0f;
      state_ = kStopped;
      running_ = false;
      return;
    }
  }
  pos_ = heard_position();
}

}  // namespace openstems
