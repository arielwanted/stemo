#!/usr/bin/env bash
# Descarga ONNX Runtime (MIT, Microsoft) en engine/third_party/ y comprueba los hashes.
#   ort-linux/    cabeceras + libonnxruntime.so x86-64 (pruebas de escritorio), del paquete NuGet
#   ort-android/  cabeceras + jni/{arm64-v8a,x86_64}/libonnxruntime.so, del AAR de Maven Central
#                 (x86_64 solo para probar en el emulador)
# Uso: bash engine/tools/fetch_ort.sh
set -euo pipefail

V=1.32.0
NUGET_SHA256=a9150bc2992cbbb6722070da9910e1ffa989a8bfc67bdd5bb8e745ca755641db
AAR_SHA256=8e8dbb412ed4939675a157702f0c1e3621b436a645af7f7244536ac20bfad628

TP="$(cd "$(dirname "$0")/.." && pwd)/third_party"
mkdir -p "$TP/dl"
cd "$TP"

get() {  # url archivo sha256
  [ -f "dl/$2" ] || curl -fL --retry 3 -o "dl/$2" "$1"
  echo "$3  dl/$2" | sha256sum -c --quiet
}
get "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$V/microsoft.ml.onnxruntime.$V.nupkg" \
    ort-nuget.nupkg "$NUGET_SHA256"
get "https://repo1.maven.org/maven2/com/microsoft/onnxruntime/onnxruntime-android/$V/onnxruntime-android-$V.aar" \
    ort-android.aar "$AAR_SHA256"

mkdir -p ort-linux/include ort-linux/lib ort-android
unzip -qjo dl/ort-nuget.nupkg 'build/native/include/*' -d ort-linux/include
unzip -qjo dl/ort-nuget.nupkg 'runtimes/linux-x64/native/*' -d ort-linux/lib
ln -sf libonnxruntime.so ort-linux/lib/libonnxruntime.so.1  # el SONAME pide .so.1
unzip -qjo dl/ort-nuget.nupkg LICENSE ThirdPartyNotices.txt -d .
unzip -qo dl/ort-android.aar 'headers/*' 'jni/arm64-v8a/*' 'jni/x86_64/*' -d ort-android
echo "ONNX Runtime $V listo en $TP"
