#!/usr/bin/env bash
# Descarga whisper.cpp (MIT, ggml-org) en engine/third_party/whisper.cpp/ y comprueba que el código
# es exactamente el del commit fijado. Lo usa la letra: reconocimiento de voz sobre la pista de voz.
# Uso: bash engine/tools/fetch_whisper.sh
set -euo pipefail

TAG=v1.9.6
COMMIT=96ec4d9823e9d0211944172da35f9f29134af990

TP="$(cd "$(dirname "$0")/.." && pwd)/third_party"
DST="$TP/whisper.cpp"
mkdir -p "$TP"
if [ ! -d "$DST/.git" ]; then
  git -c advice.detachedHead=false clone -q --depth 1 --branch "$TAG" https://github.com/ggml-org/whisper.cpp.git "$DST"
fi
GOT=$(git -C "$DST" rev-parse HEAD)
[ "$GOT" = "$COMMIT" ] || { echo "whisper.cpp: commit $GOT, se esperaba $COMMIT" >&2; exit 1; }
git -C "$DST" diff --quiet HEAD || { echo "whisper.cpp: el árbol tiene cambios locales" >&2; exit 1; }
echo "whisper.cpp $TAG listo en $DST"
