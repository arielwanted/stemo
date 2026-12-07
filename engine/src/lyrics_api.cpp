// API C de letra: vocals.wav -> mono 16 kHz -> whisper.cpp (con tiempos por palabra, DTW) -> lyrics.json.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <exception>
#include <string>
#include <vector>

#include "api_util.h"
#include "openstems/openstems_c.h"
#include "openstems/resample.h"
#include "whisper.h"

using namespace openstems;
using namespace openstems::api;

namespace {

constexpr int kRate = WHISPER_SAMPLE_RATE;  // 16 000

// Las cabezas de atención que alinean texto y audio dependen del modelo: se leen del encabezado
// del .bin (n_audio_layer, n_text_layer, n_mels, n_vocab) antes de cargarlo.
whisper_alignment_heads_preset aheads_for(const char* path) {
  FILE* f = std::fopen(path, "rb");
  if (!f) return WHISPER_AHEADS_NONE;
  int32_t h[12] = {};  // magia + n_vocab, audio ctx/state/head/layer, text ctx/state/head/layer, n_mels, ftype
  const bool ok = std::fread(h, sizeof h, 1, f) == 1;
  std::fclose(f);
  if (!ok) return WHISPER_AHEADS_NONE;
  const int vocab = h[1], audio_layers = h[5], text_layers = h[9], mels = h[10];
  const bool en = vocab == 51864;
  switch (audio_layers) {
    case 4: return en ? WHISPER_AHEADS_TINY_EN : WHISPER_AHEADS_TINY;
    case 6: return en ? WHISPER_AHEADS_BASE_EN : WHISPER_AHEADS_BASE;
    case 12: return en ? WHISPER_AHEADS_SMALL_EN : WHISPER_AHEADS_SMALL;
    case 24: return en ? WHISPER_AHEADS_MEDIUM_EN : WHISPER_AHEADS_MEDIUM;
    case 32:
      if (text_layers == 4) return WHISPER_AHEADS_LARGE_V3_TURBO;
      return mels == 128 ? WHISPER_AHEADS_LARGE_V3 : WHISPER_AHEADS_LARGE_V2;
    default: return WHISPER_AHEADS_NONE;
  }
}

void on_progress(whisper_context*, whisper_state*, int p, void* user) {
  *static_cast<float*>(user) = std::clamp(p, 0, 100) / 100.0f;
}

struct Word {
  double t;
  std::string text;
};

struct Line {
  double t0, t1;
  std::string text;
  std::vector<Word> words;
};

std::string trim(const std::string& s) {
  const size_t a = s.find_first_not_of(' ');
  if (a == std::string::npos) return "";
  return s.substr(a, s.find_last_not_of(' ') - a + 1);
}

// Con "auto", Whisper decide el idioma solo con los primeros 30 s: si son una intro sin voz se
// inventa uno (una canción en español salió en galés). Aquí se mira el tramo de 30 s con más voz.
// Devuelve nullptr si no hay voz o falla (se deja "auto").
const char* detect_language(whisper_context* ctx, const std::vector<float>& mono,
                            const std::vector<float>& rms, float floor, int threads) {
  const size_t span = 30 * 2;  // 30 s en ventanas de 0,5 s
  size_t voiced = 0, best = 0, start = 0;
  for (size_t i = 0; i < rms.size(); ++i) {
    voiced += rms[i] >= floor;
    if (i >= span) voiced -= rms[i - span] >= floor;
    if (voiced > best) {
      best = voiced;
      start = i + 1 > span ? i + 1 - span : 0;
    }
  }
  if (best == 0) return nullptr;
  const size_t a = start * (kRate / 2);
  const size_t n = std::min<size_t>(mono.size() - a, 30 * kRate);
  if (whisper_pcm_to_mel(ctx, mono.data() + a, int(n), threads) != 0) return nullptr;
  std::vector<float> probs(static_cast<size_t>(whisper_lang_max_id()) + 1);
  const int id = whisper_lang_auto_detect(ctx, 0, threads, probs.data());
  return id >= 0 ? whisper_lang_str(id) : nullptr;
}

}  // namespace

extern "C" int os_lyrics_transcribe(const char* stems_dir, const char* model_path,
                                    const char* json_path, const char* language, int threads,
                                    float* progress, char* err, int err_len) {
  if (!stems_dir || !model_path || !json_path) {
    set_err(err, err_len, "ruta NULL");
    return OS_ERR_ARGS;
  }
  float dummy = 0;
  if (!progress) progress = &dummy;
  *progress = 0;

  std::vector<float> mono;
  int rate = 0;
  try {
    const std::string e = stems_mono(stems_dir, {"vocals"}, false, mono, rate);
    if (!e.empty()) { set_err(err, err_len, e); return OS_ERR_IO; }
    if (rate != kRate) {
      const Resampler rs(rate, kRate);
      std::vector<float> r(static_cast<size_t>(rs.out_length(int64_t(mono.size()))));
      rs.process(mono.data(), int64_t(mono.size()), r.data());
      mono.swap(r);
    }
  } catch (const std::exception& ex) {
    set_err(err, err_len, ex.what());
    return OS_ERR_IO;
  }
  const double length = mono.size() / double(kRate);

  // Energía de la voz por ventanas de 0,5 s: sirve para detectar el idioma donde hay voz y para
  // descartar las frases que Whisper inventa en los silencios («Subtítulos por…»).
  const int win = kRate / 2;
  std::vector<float> rms((mono.size() + win - 1) / win, 0.0f);
  for (size_t i = 0; i < rms.size(); ++i) {
    const size_t a = i * win, b = std::min(mono.size(), a + win);
    double s = 0;
    for (size_t k = a; k < b; ++k) s += double(mono[k]) * mono[k];
    rms[i] = float(std::sqrt(s / double(std::max<size_t>(1, b - a))));
  }
  std::vector<float> sorted = rms;
  std::sort(sorted.begin(), sorted.end());
  const float loud = sorted.empty() ? 0 : sorted[sorted.size() * 9 / 10];
  // -20 dB respecto a la voz cantada y nunca por debajo de -50 dBFS (pista de voz casi vacía).
  const float floor = std::max(loud * 0.1f, 0.003f);

  whisper_log_set([](ggml_log_level, const char*, void*) {}, nullptr);
  whisper_context_params cp = whisper_context_default_params();
  cp.use_gpu = false;
  cp.flash_attn = false;  // los tiempos por palabra (DTW) no funcionan con flash attention
  cp.dtw_aheads_preset = aheads_for(model_path);
  cp.dtw_token_timestamps = cp.dtw_aheads_preset != WHISPER_AHEADS_NONE;
  whisper_context* ctx = whisper_init_from_file_with_params(model_path, cp);
  if (!ctx) {
    set_err(err, err_len, std::string(model_path) + ": no se pudo cargar el modelo");
    return OS_ERR_MODEL;
  }

  whisper_full_params fp = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH);
  fp.beam_search.beam_size = 5;
  fp.n_threads = threads > 0 ? threads : 4;
  fp.language = language && *language ? language : "auto";
  if (std::string(fp.language) == "auto") {
    const char* found = detect_language(ctx, mono, rms, floor, fp.n_threads);
    if (found) fp.language = found;
  }
  fp.print_progress = false;
  fp.print_realtime = false;
  fp.print_timestamps = false;
  fp.print_special = false;
  fp.suppress_nst = true;
  fp.progress_callback = on_progress;
  fp.progress_callback_user_data = progress;
  if (whisper_full(ctx, fp, mono.data(), int(mono.size())) != 0) {
    whisper_free(ctx);
    set_err(err, err_len, "whisper_full falló");
    return OS_ERR_RUN;
  }

  const whisper_token eot = whisper_token_eot(ctx);
  std::vector<Line> lines;
  const int ns = whisper_full_n_segments(ctx);
  for (int s = 0; s < ns; ++s) {
    Line ln;
    ln.t0 = whisper_full_get_segment_t0(ctx, s) / 100.0;
    ln.t1 = whisper_full_get_segment_t1(ctx, s) / 100.0;
    const int nt = whisper_full_n_tokens(ctx, s);
    for (int k = 0; k < nt; ++k) {
      const whisper_token_data d = whisper_full_get_token_data(ctx, s, k);
      if (d.id >= eot) continue;  // marcas especiales y de tiempo
      const std::string piece = whisper_full_get_token_text(ctx, s, k);
      if (piece.empty()) continue;
      const double t = (d.t_dtw >= 0 ? d.t_dtw : d.t0) / 100.0;
      if (ln.words.empty() || piece[0] == ' ') ln.words.push_back({t, ""});
      ln.words.back().text += piece;
    }
    for (Word& w : ln.words) w.text = trim(w.text);
    ln.words.erase(std::remove_if(ln.words.begin(), ln.words.end(),
                                  [](const Word& w) { return w.text.empty(); }),
                   ln.words.end());
    if (ln.words.empty()) continue;
    // Con DTW la línea empieza en su primera palabra (el segmento suele arrancar antes, en la intro).
    if (cp.dtw_token_timestamps) ln.t0 = ln.words.front().t;
    ln.t1 = std::max(ln.t1, ln.words.back().t);
    const size_t a = size_t(std::max(0.0, ln.t0) * 2);
    const size_t b = std::min(rms.size(), size_t(ln.t1 * 2) + 1);
    float peak = 0;
    for (size_t i = a; i < b; ++i) peak = std::max(peak, rms[i]);
    if (peak < floor) continue;
    for (size_t i = 0; i < ln.words.size(); ++i) {
      if (i) ln.text += ' ';
      ln.text += ln.words[i].text;
    }
    lines.push_back(std::move(ln));
  }
  const int lang_id = whisper_full_lang_id(ctx);
  const char* lang = lang_id >= 0 ? whisper_lang_str(lang_id) : "";
  whisper_free(ctx);

  std::string js = "{\"version\":1,\"language\":" + json_str(lang ? lang : "");
  char num[48];
  std::snprintf(num, sizeof num, ",\"length\":%.3f,\"lines\":[", length);
  js += num;
  for (size_t i = 0; i < lines.size(); ++i) {
    const Line& ln = lines[i];
    std::snprintf(num, sizeof num, "%s\n{\"t\":%.2f,\"end\":%.2f,\"text\":", i ? "," : "", ln.t0,
                  ln.t1);
    js += num;
    js += json_str(ln.text) + ",\"words\":[";
    for (size_t k = 0; k < ln.words.size(); ++k) {
      std::snprintf(num, sizeof num, "%s[%.2f,", k ? "," : "", ln.words[k].t);
      js += num;
      js += json_str(ln.words[k].text) + "]";
    }
    js += "]}";
  }
  js += "]}\n";
  if (!write_atomic(json_path, js)) {
    set_err(err, err_len, std::string(json_path) + ": no se pudo escribir");
    return OS_ERR_IO;
  }
  *progress = 1;
  return OS_OK;
}
