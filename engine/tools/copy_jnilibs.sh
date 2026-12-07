#!/usr/bin/env bash
# Copia el motor (libopenstems.so) y ONNX Runtime (libonnxruntime.so) a los jniLibs de la app.
# Antes: bash engine/tools/build_android.sh arm64-v8a x86_64
# Uso: bash engine/tools/copy_jnilibs.sh [ABI ...]   (por defecto: arm64-v8a x86_64)
set -euo pipefail

ENGINE="$(cd "$(dirname "$0")/.." && pwd)"
DST="$ENGINE/../app/android/app/src/main/jniLibs"
for ABI in "${@:-arm64-v8a x86_64}"; do
  for ABI1 in $ABI; do
    B="$ENGINE/build-android-$ABI1"
    [ -f "$B/libopenstems.so" ] || { echo "Falta $B: bash engine/tools/build_android.sh $ABI1"; exit 1; }
    mkdir -p "$DST/$ABI1"
    cp "$B/libopenstems.so" "$ENGINE/third_party/ort-android/jni/$ABI1/libonnxruntime.so" "$DST/$ABI1/"
    echo "$ABI1: $(du -ch "$DST/$ABI1"/*.so | tail -1 | cut -f1)"
  done
done
