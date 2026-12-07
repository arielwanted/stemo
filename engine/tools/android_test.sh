#!/usr/bin/env bash
# Ejecuta las pruebas del motor en un dispositivo o emulador Android por adb.
# Antes: bash engine/tools/build_android.sh <ABI>
# Uso: bash engine/tools/android_test.sh [ABI] [hilos]   (ABI por defecto: la del dispositivo)
set -euo pipefail

ENGINE="$(cd "$(dirname "$0")/.." && pwd)"
W="$ENGINE/../models/weights"
ADB="${ADB:-$HOME/Android/Sdk/platform-tools/adb}"
ABI="${1:-$("$ADB" shell getprop ro.product.cpu.abi | tr -d '\r')}"
THREADS="${2:-4}"
B="$ENGINE/build-android-$ABI"
D=/data/local/tmp/openstems
[ -f "$B/test_capi" ] || { echo "Falta $B: bash engine/tools/build_android.sh $ABI"; exit 1; }

"$ADB" shell "mkdir -p $D/stft_ref $D/song_ref $D/song_ref_6s $D/audio_ref $D/out $D/beats_ref $D/beats_ref_short"
"$ADB" push -q "$ENGINE/third_party/ort-android/jni/$ABI/libonnxruntime.so" "$B/libopenstems.so" \
  "$B"/test_stft "$B"/test_separate "$B"/test_track "$B"/test_capi "$B"/test_audio "$B"/test_beats "$D/"
"$ADB" push -q "$W/ort/htdemucs_fp16w.ort" "$W/ort/htdemucs_int8_matmul.ort" "$W/ort/htdemucs_6s_fp16w.ort" "$W/ort/beat_this_final0_fp16w.ort" "$D/"
"$ADB" push -q "$W"/test/beats_ref/* "$D/beats_ref/"
"$ADB" push -q "$W"/test/beats_ref_short/* "$D/beats_ref_short/"
"$ADB" push -q "$W"/test/stft_ref/*.f32 "$D/stft_ref/"
"$ADB" push -q "$W"/test/song_ref/*.f32 "$D/song_ref/"
"$ADB" push -q "$W"/test/song_ref_6s/*.f32 "$D/song_ref_6s/"
"$ADB" push -q "$W"/test/audio_ref/* "$D/audio_ref/"

run() { echo "== $*"; "$ADB" shell "cd $D && LD_LIBRARY_PATH=. ./$*"; }
run test_stft stft_ref
run test_audio audio_ref all
run test_separate htdemucs_fp16w.ort stft_ref "$THREADS" 60
run test_separate htdemucs_int8_matmul.ort stft_ref "$THREADS" 30
run test_capi htdemucs_fp16w.ort song_ref out "$THREADS" 40
# Cascada de 6 pistas como en la app: 2 sesiones de 4 hilos.
run test_capi htdemucs_fp16w.ort song_ref_6s out6 4 40 2 1 0.25 htdemucs_6s_fp16w.ort
run test_beats beat_this_final0_fp16w.ort beats_ref final0 "$THREADS"
run test_beats beat_this_final0_fp16w.ort beats_ref_short final0 "$THREADS"
echo "Todo OK en $("$ADB" shell getprop ro.product.model | tr -d '\r') ($ABI)"
