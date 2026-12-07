#!/usr/bin/env bash
# Descarga NNLS-Chroma/Chordino (GPL-2.0 o posterior, Matthias Mauch, QMUL) y el Vamp Plugin SDK
# (licencia tipo MIT, Chris Cannam, QMUL) en engine/third_party/, comprueba el commit fijado y
# aplica tools/patches/nnls-chroma-sin-boost.patch (quita Boost: solo servía para leer un
# chord.dict externo; se usa siempre el diccionario interno).
# Uso: bash engine/tools/fetch_chordino.sh
set -euo pipefail

NNLS_COMMIT=4c5f214a75cb354f8d8c933e161377c5b4d83713   # master, 2020-04-22
VAMP_TAG=vamp-plugin-sdk-v2.10
VAMP_COMMIT=67adfc2bf9486912a0fce5123cf54360ea2678bc

ENG="$(cd "$(dirname "$0")/.." && pwd)"
TP="$ENG/third_party"
PATCH="$ENG/tools/patches/nnls-chroma-sin-boost.patch"
mkdir -p "$TP"

fetch() {  # carpeta url commit [rama/tag]
  local dst="$TP/$1" url=$2 commit=$3 ref=${4:-}
  if [ ! -d "$dst/.git" ]; then
    if [ -n "$ref" ]; then
      git -c advice.detachedHead=false clone -q --depth 1 --branch "$ref" "$url" "$dst"
    else
      git init -q "$dst"
      git -C "$dst" fetch -q --depth 1 "$url" "$commit"
      git -c advice.detachedHead=false -C "$dst" checkout -q FETCH_HEAD
    fi
  fi
  local got; got=$(git -C "$dst" rev-parse HEAD)
  [ "$got" = "$commit" ] || { echo "$1: commit $got, se esperaba $commit" >&2; exit 1; }
}

fetch vamp-plugin-sdk https://github.com/vamp-plugins/vamp-plugin-sdk.git "$VAMP_COMMIT" "$VAMP_TAG"
git -C "$TP/vamp-plugin-sdk" diff --quiet HEAD || { echo "Vamp SDK: el árbol tiene cambios locales" >&2; exit 1; }

fetch nnls-chroma https://github.com/c4dm/nnls-chroma.git "$NNLS_COMMIT"
cd "$TP/nnls-chroma"
if git diff --quiet HEAD; then
  git apply "$PATCH"
elif ! git apply --reverse --check "$PATCH" 2>/dev/null; then
  echo "nnls-chroma: cambios locales distintos del parche" >&2; exit 1
fi
echo "Chordino ($NNLS_COMMIT) y Vamp SDK $VAMP_TAG listos en $TP"
