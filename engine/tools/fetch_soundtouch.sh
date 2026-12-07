#!/usr/bin/env bash
# Descarga SoundTouch (LGPL-2.1, Olli Parviainen) en engine/third_party/soundtouch/ y comprueba
# que el código es exactamente el del commit fijado (Codeberg genera los tarballs al vuelo y su
# hash no es estable; el id del commit sí lo es y cubre todo el árbol).
# Uso: bash engine/tools/fetch_soundtouch.sh
set -euo pipefail

TAG=2.4.1
COMMIT=0047e0b1ecfceb041348579119bf79b73a322a3a

TP="$(cd "$(dirname "$0")/.." && pwd)/third_party"
DST="$TP/soundtouch"
mkdir -p "$TP"
if [ ! -d "$DST/.git" ]; then
  git -c advice.detachedHead=false clone -q --depth 1 --branch "$TAG" https://codeberg.org/soundtouch/soundtouch.git "$DST"
fi
GOT=$(git -C "$DST" rev-parse HEAD)
[ "$GOT" = "$COMMIT" ] || { echo "SoundTouch: commit $GOT, se esperaba $COMMIT" >&2; exit 1; }
git -C "$DST" diff --quiet HEAD || { echo "SoundTouch: el árbol tiene cambios locales" >&2; exit 1; }
echo "SoundTouch $TAG listo en $DST"
