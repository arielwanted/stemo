// WAV malformados: no deben reservar memoria según el encabezado ni romper nada.
// Uso: test_wavbad DIR_TEMPORAL
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "openstems/audio.h"

namespace {
void put32(std::vector<unsigned char>& v, uint32_t x) {
  for (int i = 0; i < 4; ++i) v.push_back(static_cast<unsigned char>(x >> (8 * i)));
}
void put16(std::vector<unsigned char>& v, uint16_t x) {
  v.push_back(static_cast<unsigned char>(x));
  v.push_back(static_cast<unsigned char>(x >> 8));
}
void tag(std::vector<unsigned char>& v, const char* t) { v.insert(v.end(), t, t + 4); }

std::vector<unsigned char> wav(uint32_t data_size, std::size_t real_bytes) {
  std::vector<unsigned char> v;
  tag(v, "RIFF");
  put32(v, 36 + data_size);
  tag(v, "WAVE");
  tag(v, "fmt ");
  put32(v, 16);
  put16(v, 1);
  put16(v, 2);
  put32(v, 44100);
  put32(v, 44100 * 4);
  put16(v, 4);
  put16(v, 16);
  tag(v, "data");
  put32(v, data_size);
  v.insert(v.end(), real_bytes, 0);
  return v;
}

bool write(const std::string& path, const std::vector<unsigned char>& v) {
  std::FILE* f = std::fopen(path.c_str(), "wb");
  if (!f) return false;
  const bool ok = std::fwrite(v.data(), 1, v.size(), f) == v.size();
  std::fclose(f);
  return ok;
}
}  // namespace

int main(int argc, char** argv) {
  if (argc < 2) {
    std::fprintf(stderr, "uso: test_wavbad DIR_TEMPORAL\n");
    return 2;
  }
  const std::string path = std::string(argv[1]) + "/malformado.wav";
  int fails = 0;
  auto check = [&](const char* name, bool cond) {
    std::printf("%s %s\n", cond ? "ok  " : "FALLA", name);
    if (!cond) ++fails;
  };
  openstems::PcmAudio pcm;
  std::string err;

  // Encabezado que anuncia ~4 GB pero el archivo trae 400 bytes: se lee lo que hay.
  if (!write(path, wav(0xFFFFFFF0u, 400))) return 2;
  check("tamaño mentiroso: acepta lo que hay", openstems::decode_wav(path, pcm, err) && pcm.interleaved.size() == 200);

  // Sin datos reales: no falla ni reserva nada raro.
  pcm = {};
  if (!write(path, wav(0xFFFFFFF0u, 0))) return 2;
  openstems::decode_wav(path, pcm, err);
  check("sin datos: vacío", pcm.interleaved.empty());

  // Tamaño correcto: control.
  pcm = {};
  if (!write(path, wav(400, 400))) return 2;
  check("tamaño correcto", openstems::decode_wav(path, pcm, err) && pcm.interleaved.size() == 200);

  std::remove(path.c_str());
  return fails ? 1 : 0;
}
