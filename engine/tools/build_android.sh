#!/usr/bin/env bash
# Compila el motor para Android con el NDK. Resultado: engine/build-android-<ABI>/libopenstems.so
# Uso: bash engine/tools/build_android.sh [arm64-v8a|x86_64 ...]   (por defecto: arm64-v8a)
#   x86_64 solo sirve para probar en el emulador; la app se distribuye en arm64-v8a.
set -euo pipefail

ENGINE="$(cd "$(dirname "$0")/.." && pwd)"
SDK="${ANDROID_HOME:-$HOME/Android/Sdk}"
NDK="${ANDROID_NDK:-$SDK/ndk/28.2.13676358}"
CMAKE_BIN="$SDK/cmake/3.22.1/bin"
API=26  # Android 8.0 (lo mínimo razonable para gama media-alta)

for ABI in "${@:-arm64-v8a}"; do
  B="$ENGINE/build-android-$ABI"
  "$CMAKE_BIN/cmake" -S "$ENGINE" -B "$B" -G Ninja \
    -DCMAKE_MAKE_PROGRAM="$CMAKE_BIN/ninja" \
    -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI="$ABI" -DANDROID_PLATFORM="android-$API" -DANDROID_STL=c++_static \
    -DCMAKE_BUILD_TYPE=Release > /dev/null
  "$CMAKE_BIN/cmake" --build "$B"
  "$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip" --strip-unneeded "$B/libopenstems.so"
  echo "$ABI: $(du -h "$B/libopenstems.so" | cut -f1)  $B/libopenstems.so"
done
