// Mezclador (sin salida de audio): crea 4 WAV sintéticos y comprueba rampas, ganancias, pausa,
// saltos sin chasquido, bucle A-B, final de canción, niveles y errores.
// Uso: test_mixer DIR_TEMPORAL

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <string>
#include <vector>

#include "openstems/mixer.h"
#include "openstems/openstems_c.h"

using openstems::Mixer;

namespace {

int failures = 0;
void check(bool ok, const char* what) {
  std::printf("%s %s\n", ok ? "OK   " : "FALLO", what);
  if (!ok) ++failures;
}

void write_wav(const std::string& path, int64_t frames, int16_t value, double hz = 0) {
  std::FILE* f = std::fopen(path.c_str(), "wb");
  const uint32_t data = uint32_t(frames * 4);
  auto u32 = [&](uint32_t v) { std::fwrite(&v, 4, 1, f); };
  auto u16 = [&](uint16_t v) { std::fwrite(&v, 2, 1, f); };
  std::fwrite("RIFF", 1, 4, f); u32(36 + data); std::fwrite("WAVEfmt ", 1, 8, f);
  u32(16); u16(1); u16(2); u32(44100); u32(44100 * 4); u16(4); u16(16);
  std::fwrite("data", 1, 4, f); u32(data);
  std::vector<int16_t> buf(static_cast<std::size_t>(frames * 2), value);
  if (hz > 0)
    for (int64_t i = 0; i < frames; ++i)
      buf[2 * i] = buf[2 * i + 1] = int16_t(std::lround(value * std::sin(2 * M_PI * hz * i / 44100.0)));
  std::fwrite(buf.data(), 2, buf.size(), f);
  std::fclose(f);
}

// Renderiza n frames en bloques de 192 (como un callback real) y devuelve el canal izquierdo.
std::vector<float> run(Mixer& m, int n) {
  std::vector<float> out(static_cast<std::size_t>(2 * n)), left(static_cast<std::size_t>(n));
  for (int i = 0; i < n; i += 192) m.render(out.data() + 2 * i, std::min(192, n - i));
  for (int i = 0; i < n; ++i) left[i] = out[2 * i];
  return left;
}
// Frecuencia por cruces por cero (subidas).
double freq(const std::vector<float>& v) {
  int up = 0;
  for (std::size_t i = 1; i < v.size(); ++i) up += v[i - 1] < 0 && v[i] >= 0;
  return up * 44100.0 / double(v.size());
}
float max_step(const std::vector<float>& v) {
  float s = 0;
  for (std::size_t i = 1; i < v.size(); ++i) s = std::max(s, std::fabs(v[i] - v[i - 1]));
  return s;
}

}  // namespace

int main(int argc, char** argv) {
  const std::string dir = argc > 1 ? argv[1] : "mixer_tmp";
  std::filesystem::create_directories(dir);
  const char* names[] = {"drums", "bass", "other", "vocals"};
  const int16_t vals[] = {3277, 6554, 9830, 13107};  // 0,1 0,2 0,3 0,4
  for (int s = 0; s < 4; ++s) write_wav(dir + "/" + names[s] + ".wav", s == 3 ? 44100 : 50000, vals[s]);

  Mixer m;
  std::string err;
  check(m.open(dir, err), "abre las 4 pistas");
  check(m.length() == 50000, "duración = la pista más larga");
  {
    float w[100];
    check(m.waveform(3, w, 100) && std::fabs(w[0] - 0.4f) < 1e-3 && w[99] == 0.0f,
          "forma de onda: pico de cada bloque; 0 donde la pista ya acabó");
    check(!m.waveform(4, w, 100) && !m.waveform(0, w, 0), "forma de onda: argumentos malos");
  }
  check(max_step(run(m, 1000)) == 0 && !m.playing(), "parado: silencio");

  m.play();
  auto v = run(m, 2000);
  check(std::fabs(v[1999] - 1.0f) < 1e-3, "suma de las 4 pistas = 1,0");
  check(v[0] < 0.01f && max_step(v) < 0.003f, "arranque con rampa (sin chasquido)");
  check(m.take_level(3) > 0.39f && m.take_level(3) == 0.0f, "nivel de pico (y se reinicia al leerlo)");

  m.set_gain(3, 0.0f);
  v = run(m, 1000);
  check(std::fabs(v[999] - 0.6f) < 1e-3 && max_step(v) < 0.003f, "silenciar la voz con rampa");
  m.set_gain(3, 1.0f);
  run(m, 1000);

  m.seek(10000);
  v = run(m, 2000);
  check(max_step(v) < 0.003f, "salto mientras suena: baja, salta y sube (sin chasquido)");
  check(m.position() > 10000 && m.position() <= 12000, "salto: posición nueva");

  m.set_loop(20000, 21000);
  m.seek(20500);
  v = run(m, 5000);
  check(m.position() >= 20000 && m.position() < 21000 && m.playing(), "bucle A-B");
  check(max_step(v) < 0.003f, "bucle A-B sin chasquido");
  m.set_loop(0, 0);

  m.pause();
  v = run(m, 1000);
  check(!m.playing() && v[999] == 0.0f && max_step(v) < 0.003f, "pausa con rampa y se para");
  const int64_t paused_at = m.position();
  run(m, 1000);
  check(m.position() == paused_at, "en pausa no avanza");

  m.seek(49000);
  m.play();
  run(m, 2000);
  check(!m.playing() && m.position() == 50000, "se para al final");
  m.play();
  run(m, 10);
  check(m.playing() && m.position() < 100, "play al final vuelve al principio");

  // Tempo y tono (SoundTouch): seno de 440 Hz y 0,4 de amplitud en la voz, el resto en silencio.
  const std::string sdir = dir + "/seno";
  std::filesystem::create_directories(sdir);
  for (int s = 0; s < 4; ++s) write_wav(sdir + "/" + names[s] + ".wav", 44100 * 6, s == 3 ? 13107 : 0, 440);
  Mixer t;
  check(t.open(sdir, err), "abre las pistas del seno");
  const float sine_step = 0.4f * float(2 * M_PI * 440 / 44100) * 1.05f;  // paso máximo del propio seno
  t.play();
  v = run(t, 4410);
  check(std::fabs(freq(v) - 440) < 15 && t.position() == 4410, "tempo 1, tono 0: sin SoundTouch");

  t.set_tempo(1.25f);
  v = run(t, 8820);  // incluye el cambio de modo (baja, cambia, sube)
  check(max_step(v) < sine_step, "pasar a tempo 1,25 sin chasquido");
  int64_t p0 = t.position();
  v = run(t, 22050);
  const int64_t adv = t.position() - p0;
  std::printf("      tempo 1,25: %lld frames en 22050, %.1f Hz\n", (long long)adv, freq(v));
  check(std::fabs(double(adv) - 1.25 * 22050) < 1500, "tempo 1,25: avanza 1,25 veces más rápido");
  check(std::fabs(freq(v) - 440) < 15, "tempo 1,25: el tono no cambia");

  t.set_tempo(1.1f);  // dentro del modo: cambio continuo
  v = run(t, 4410);
  check(max_step(v) < sine_step, "cambiar tempo mientras suena sin chasquido");

  t.set_tempo(1.0f);
  t.set_pitch(12.0f);
  run(t, 8820);
  p0 = t.position();
  v = run(t, 22050);
  std::printf("      tono +12: %lld frames en 22050, %.1f Hz\n", (long long)(t.position() - p0), freq(v));
  check(std::fabs(freq(v) - 880) < 25, "tono +12: una octava arriba");
  check(std::fabs(double(t.position() - p0) - 22050) < 1500, "tono +12: la velocidad no cambia");

  t.set_pitch(-3.0f);
  v = run(t, 8820);  // viene de 880 Hz: su paso máximo es el doble
  check(max_step(v) < 2 * sine_step, "cambiar tono mientras suena sin chasquido");
  v = run(t, 22050);
  check(std::fabs(freq(v) - 440 * std::pow(2.0, -3 / 12.0)) < 15, "tono -3 semitonos");

  t.seek(44100 * 2);
  v = run(t, 4410);
  check(max_step(v) < sine_step, "salto con SoundTouch sin chasquido");
  check(std::llabs(t.position() - (44100 * 2 + 4410)) < 1500, "salto con SoundTouch: posición nueva");

  t.set_loop(44100 * 3, 44100 * 3 + 22050);
  t.seek(44100 * 3);
  v = run(t, 44100);
  check(t.position() >= 44100 * 3 && t.position() < 44100 * 3 + 22050, "bucle A-B con SoundTouch");
  check(max_step(v) < sine_step * 1.5f, "bucle A-B con SoundTouch sin chasquido");
  t.set_loop(0, 0);

  t.pause();
  v = run(t, 4410);
  check(!t.playing() && v.back() == 0.0f && max_step(v) < sine_step, "pausa con SoundTouch: rampa y se para");
  const int64_t tp = t.position();
  t.play();
  run(t, 441);
  check(std::llabs(t.position() - tp) < 1500, "reanudar con SoundTouch sigue donde estaba");

  t.set_pitch(0.0f);
  run(t, 8820);
  p0 = t.position();
  v = run(t, 4410);
  bool exact = true;  // vuelta al original: la muestra exacta del WAV
  for (int i = 0; i < 4410; ++i)
    exact = exact && std::fabs(v[i] - float(std::lround(13107 * std::sin(2 * M_PI * 440 * (p0 + i) / 44100.0))) / 32768.0f) < 1e-6f;
  check(exact, "tempo 1 y tono 0 otra vez: sonido idéntico al original");

  t.set_tempo(1.5f);
  t.seek(44100 * 6 - 4410);
  run(t, 44100);
  check(!t.playing() && t.position() == 44100 * 6, "con SoundTouch se para al final");

  // Metrónomo sobre pistas mudas: el clic cae en el pulso, con acento, y sigue a la velocidad.
  {
    const std::string cdir = dir + "/clics";
    std::filesystem::create_directories(cdir);
    for (const char* n : {"drums", "bass", "other", "vocals"}) write_wav(cdir + "/" + n + ".wav", 44100 * 4, 0);
    Mixer c;
    check(c.open(cdir, err), "abre las pistas mudas");
    // Ordena aunque lleguen desordenados; el acento va con su pulso.
    const double beats[] = {1.0, 0.5, 1.5, 2.0};
    const uint8_t acc[] = {0, 1, 0, 0};
    c.set_clicks(beats, acc, 4);
    auto onsets = [](const std::vector<float>& v) {
      std::vector<int> o;
      for (int i = 0; i < int(v.size()); ++i)
        if (std::fabs(v[std::size_t(i)]) > 0.02f && (o.empty() || i - o.back() > 4410)) o.push_back(i);
      return o;
    };
    auto peak = [](const std::vector<float>& v, int from) {
      float p = 0;
      for (int i = from; i < from + 1764 && i < int(v.size()); ++i) p = std::max(p, std::fabs(v[std::size_t(i)]));
      return p;
    };
    c.play();
    std::vector<float> v = run(c, 44100);
    check(onsets(v).empty(), "metrónomo apagado: silencio");
    c.set_click_gain(1.0f);
    c.pause();
    run(c, 4410);  // deja apagarse la cola de un clic que hubiera empezado
    c.seek(0);  // en pausa: sin rampa de salto, la salida empieza en el frame 0
    c.play();
    v = run(c, 44100 * 2 - 4410);
    const auto o = onsets(v);
    check(o.size() == 3 && std::abs(o[0] - 22050) < 200 && std::abs(o[1] - 44100) < 200 &&
              std::abs(o[2] - 66150) < 200,
          "clics en 0,5 / 1,0 / 1,5 s");
    check(o.size() == 3 && peak(v, o[0]) > 1.3f * peak(v, o[1]), "acento en el primer pulso del compás");
    c.set_tempo(1.5f);
    c.seek(0);
    v = run(c, 44100 * 2);
    const auto f = onsets(v);
    // A 1,5x, 0,5 s de la canción se oyen a los 0,333 s (margen: la latencia estimada de SoundTouch).
    check(f.size() >= 3 && std::abs(f[0] - 14700) < 1500 && std::abs(f[1] - 29400) < 1500,
          "tempo 1,5: los clics siguen a la velocidad");
    c.set_tempo(1.0f);
    c.set_loop(44100 * 9 / 10, 44100 * 11 / 10);  // bucle 0,9..1,1 s con el pulso de 1,0 dentro
    c.seek(44100 * 9 / 10);
    v = run(c, 44100);
    check(onsets(v).size() == 5, "bucle: un clic por vuelta");
    c.set_loop(0, 0);
    // Salida dividida: el clic solo suena a la izquierda.
    c.set_split(true);
    c.seek(0);
    {
      std::vector<float> st(2 * 44100);
      for (int at = 0; at < 44100; at += 441) c.render(st.data() + 2 * at, 441);
      float left = 0, right = 0;
      for (int i = 0; i < 44100; ++i) {
        left = std::max(left, std::fabs(st[2 * i]));
        right = std::max(right, std::fabs(st[2 * i + 1]));
      }
      check(left > 0.1f && right == 0.0f, "dividida: el clic no llega a la derecha");
    }
    c.set_split(false);
    c.set_clicks(nullptr, nullptr, 0);
    c.seek(0);
    check(onsets(run(c, 44100 * 2)).empty(), "sin pulsos: silencio");
  }

  // 6 pistas (cascada): guitar y piano se suman; con solo una de las dos, se abren 4.
  check(m.stems() == 4, "4 pistas: stems() = 4");
  {  // Salida dividida: pistas a 0,1 0,2 0,3 0,4
    Mixer s;
    check(s.open(dir, err), "abre para dividir");
    for (int i = 0; i < 4; ++i) s.set_split_gain(i, i == 3 ? 1.0f : 0.0f, i == 3 ? 0.0f : 1.0f);
    s.set_split(true);
    s.play();
    std::vector<float> st(2 * 2000);
    s.render(st.data(), 2000);
    check(std::fabs(st[3998] - 0.4f) < 1e-3 && std::fabs(st[3999] - 0.6f) < 1e-3,
          "dividida: voz a la izquierda, resto a la derecha");
    float first = 0;
    for (int i = 0; i < 441; ++i) first = std::max(first, st[2 * i + 1]);
    check(first <= 0.6f + 1e-3f, "dividida: al arrancar no se cuela la mezcla completa a la derecha");
    s.set_split(false);
    s.render(st.data(), 2000);
    check(std::fabs(st[3998] - 1.0f) < 1e-3 && std::fabs(st[3999] - 1.0f) < 1e-3, "volver a estéreo normal");
  }
  {
    const std::string d6 = dir + "/seis";
    std::filesystem::create_directories(d6);
    const char* n6[] = {"drums", "bass", "other", "vocals", "guitar", "piano"};
    for (int s = 0; s < 6; ++s) write_wav(d6 + "/" + n6[s] + ".wav", 44100, 3277);  // 0,1 cada una
    Mixer m6;
    check(m6.open(d6, err) && m6.stems() == 6, "abre las 6 pistas");
    m6.play();
    auto v6 = run(m6, 2000);
    check(std::fabs(v6[1999] - 0.6f) < 1e-3, "suma de las 6 pistas = 0,6");
    m6.set_gain(5, 0.0f);
    v6 = run(m6, 1000);
    check(std::fabs(v6[999] - 0.5f) < 1e-3, "silenciar el piano");
    float w[10];
    check(m6.waveform(5, w, 10) && !m6.waveform(6, w, 10), "forma de onda de la 6.ª pista");
    std::filesystem::remove(d6 + "/piano.wav");
    check(m6.open(d6, err) && m6.stems() == 4 && !m6.waveform(4, w, 10), "sin piano.wav: 4 pistas");
  }
  {  // Multipista (secuencias): track01..NN consecutivas, de largos distintos.
    const std::string dm = dir + "/multi";
    std::filesystem::remove_all(dm);
    std::filesystem::create_directories(dm);
    auto track = [&](int k) { return dm + "/track" + (k < 10 ? "0" : "") + std::to_string(k) + ".wav"; };
    for (int k = 1; k <= 8; ++k) write_wav(track(k), 4410 * k, 1638);  // 0,05 cada una
    Mixer mm;
    check(mm.open(dm, err) && mm.stems() == 8, "multipista: abre 8 pistas");
    check(mm.length() == 4410 * 8, "multipista: dura lo que la más larga");
    mm.play();
    auto v = run(mm, 2000);
    check(std::fabs(v[1999] - 0.4f) < 1e-3, "multipista: suma de las 8 = 0,4");
    mm.set_gain(7, 0.0f);
    v = run(mm, 1000);
    check(std::fabs(v[999] - 0.35f) < 1e-3, "multipista: silenciar la 8.ª");
    mm.set_gain(7, 1.0f);
    mm.seek(4410 * 7 + 100);
    v = run(mm, 2000);
    check(std::fabs(v[1999] - 0.05f) < 1e-3, "multipista: las pistas acabadas suenan a silencio");
    run(mm, 4410);
    check(!mm.playing() && mm.position() == 4410 * 8, "multipista: se para al acabar la más larga");
    float w[8];
    check(mm.waveform(0, w, 8) && w[0] > 0.04f && w[1] == 0.0f && w[7] == 0.0f,
          "multipista: onda de una pista corta");
    std::filesystem::remove(track(5));
    check(mm.open(dm, err) && mm.stems() == 4, "multipista: un hueco corta la serie");
    for (int k = 1; k <= 33; ++k) write_wav(track(k), 100, 100);
    check(mm.open(dm, err) && mm.stems() == 32 && !mm.waveform(32, w, 8), "multipista: tope de 32");
  }

  // API C: abre, y en escritorio play falla con un motivo.
  char e[256];
  os_player* p = os_player_open(dir.c_str(), e, sizeof e);
  check(p && os_player_length(p) == 50000, "os_player_open");
  check(p && os_player_stems(p) == 4, "os_player_stems");
  check(p && os_player_play(p) == OS_ERR_AUDIO && os_player_error(p)[0], "escritorio: play da OS_ERR_AUDIO");
  os_player_close(p);
  check(!os_player_open((dir + "/no_hay").c_str(), e, sizeof e) && e[0], "carpeta sin pistas -> error");

  // Exportar la mezcla (las pistas de dir: 0,1 0,2 0,3 0,4; la más larga, 50000 frames).
  {
    const std::string out = dir + "/mezcla.wav";
    auto read = [&] {  // canal izquierdo; vacío si el tamaño de la cabecera no cuadra
      std::vector<float> v;
      std::FILE* f = std::fopen(out.c_str(), "rb");
      if (!f) return v;
      unsigned char h[44];
      uint32_t bytes = 0;
      if (std::fread(h, 1, 44, f) == 44) std::memcpy(&bytes, h + 40, 4);
      int16_t s[2];
      while (std::fread(s, 2, 2, f) == 2) v.push_back(s[0] / 32768.0f);
      std::fclose(f);
      if (v.size() * 4 != bytes) v.clear();
      return v;
    };
    auto peak = [](const std::vector<float>& v) {
      float p = 0;
      for (float x : v) p = std::max(p, std::fabs(x));
      return p;
    };
    const float solo[] = {1, 0, 0, 0}, all[] = {1, 1, 1, 1}, loud[] = {2, 2, 2, 2};
    check(os_mix_export(dir.c_str(), solo, 4, 1, 0, out.c_str(), e, sizeof e) == OS_OK, "exportar");
    auto x = read();
    check(x.size() == 50000, "exportar: misma duración");
    check(!x.empty() && peak(x) < 0.101f && std::fabs(x[22050] - 0.1f) < 1e-3,
          "exportar: las pistas mudas no suenan ni al principio");
    os_mix_export(dir.c_str(), all, 4, 0.5f, 0, out.c_str(), e, sizeof e);
    x = read();
    check(std::llabs(int64_t(x.size()) - 100000) < 4410, "exportar a 0,5x: el doble de larga");
    os_mix_export(dir.c_str(), loud, 4, 1, 0, out.c_str(), e, sizeof e);
    x = read();
    check(!x.empty() && x[22050] > 0.999f, "exportar: satura sin dar la vuelta");
    Mixer again;
    check(again.open(dir, err) && again.length() == 50000, "exportar: pistas intactas");
    check(os_mix_export(dir.c_str(), all, 6, 1, 0, out.c_str(), e, sizeof e) == OS_ERR_ARGS && e[0],
          "exportar: ganancias de más -> error");
    check(os_mix_export(dir.c_str(), all, 4, 1, 0, (dir + "/no/hay.wav").c_str(), e, sizeof e) == OS_ERR_IO,
          "exportar: destino imposible -> error");
  }

  std::printf(failures ? "FALLO (%d)\n" : "OK\n", failures);
  return failures ? 1 : 0;
}
