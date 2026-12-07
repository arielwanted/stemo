cmake_minimum_required(VERSION 3.22)
project(openstems_engine LANGUAGES CXX)

# Que los binarios no lleven rutas del equipo que compila (__FILE__, depuración).
# Va antes de add_subdirectory/add_library para que alcance a las dependencias.
add_compile_options("-ffile-prefix-map=$ENV{HOME}=."
                    "-ffile-prefix-map=${CMAKE_CURRENT_SOURCE_DIR}=engine")

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

# Todo oculto salvo lo marcado OS_API (la API C)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

option(OPENSTEMS_BUILD_TESTS "Compilar las pruebas" ON)

# ONNX Runtime precompilado (bash tools/fetch_ort.sh).
#   escritorio: third_party/ort-linux   (include/, lib/)
#   Android:    third_party/ort-android (headers/, jni/<ABI>/), del AAR de Maven
if(ANDROID)
  set(_ort_default "${CMAKE_CURRENT_SOURCE_DIR}/third_party/ort-android")
else()
  set(_ort_default "${CMAKE_CURRENT_SOURCE_DIR}/third_party/ort-linux")
endif()
set(OPENSTEMS_ORT_DIR "${_ort_default}" CACHE PATH "Carpeta de ONNX Runtime")
if(ANDROID)
  set(ORT_INCLUDE "${OPENSTEMS_ORT_DIR}/headers")
  set(ORT_LIB "${OPENSTEMS_ORT_DIR}/jni/${ANDROID_ABI}/libonnxruntime.so")
else()
  set(ORT_INCLUDE "${OPENSTEMS_ORT_DIR}/include")
  set(ORT_LIB "${OPENSTEMS_ORT_DIR}/lib/libonnxruntime.so")
endif()
if(NOT EXISTS "${ORT_LIB}")
  message(FATAL_ERROR "No está ${ORT_LIB}: ejecuta bash engine/tools/fetch_ort.sh")
endif()

add_library(onnxruntime SHARED IMPORTED)
set_target_properties(onnxruntime PROPERTIES
  IMPORTED_LOCATION "${ORT_LIB}"
  INTERFACE_INCLUDE_DIRECTORIES "${ORT_INCLUDE}")
get_filename_component(ORT_LIB_DIR "${ORT_LIB}" DIRECTORY)

# DSP puro (sin dependencias): STFT/iSTFT y remuestreo
add_library(openstems_stft STATIC src/stft.cpp src/resample.cpp)
target_include_directories(openstems_stft PUBLIC include)
set_target_properties(openstems_stft PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_compile_options(openstems_stft PRIVATE -Wall -Wextra)

# Motor: STFT -> ONNX Runtime -> iSTFT
add_library(openstems_engine STATIC src/separator.cpp src/beats.cpp)
target_link_libraries(openstems_engine PUBLIC openstems_stft onnxruntime)
set_target_properties(openstems_engine PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_compile_options(openstems_engine PRIVATE -Wall -Wextra)

# SoundTouch (LGPL-2.1, bash tools/fetch_soundtouch.sh): tempo y tono del mezclador. Se compila aquí
# (solo lo necesario, sin BPM) con muestras float y NEON en arm64, como su propio CMakeLists.
set(ST_DIR "${CMAKE_CURRENT_SOURCE_DIR}/third_party/soundtouch")
if(NOT EXISTS "${ST_DIR}/include/SoundTouch.h")
  message(FATAL_ERROR "No está SoundTouch: ejecuta bash engine/tools/fetch_soundtouch.sh")
endif()
set(ST_SRC "${ST_DIR}/source/SoundTouch")
add_library(soundtouch STATIC
  ${ST_SRC}/AAFilter.cpp ${ST_SRC}/FIFOSampleBuffer.cpp ${ST_SRC}/FIRFilter.cpp
  ${ST_SRC}/InterpolateCubic.cpp ${ST_SRC}/InterpolateLinear.cpp ${ST_SRC}/InterpolateShannon.cpp
  ${ST_SRC}/RateTransposer.cpp ${ST_SRC}/SoundTouch.cpp ${ST_SRC}/TDStretch.cpp
  ${ST_SRC}/cpu_detect_x86.cpp ${ST_SRC}/sse_optimized.cpp ${ST_SRC}/mmx_optimized.cpp)
target_include_directories(soundtouch PUBLIC "${ST_DIR}/include")
target_compile_definitions(soundtouch PUBLIC SOUNDTOUCH_FLOAT_SAMPLES
  SOUNDTOUCH_PREVENT_CLICK_AT_RATE_CROSSOVER=1)  # sin chasquido al pasar de agudo a grave
target_compile_options(soundtouch PRIVATE -O3 -ffast-math -w)
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64)")
  target_compile_definitions(soundtouch PRIVATE SOUNDTOUCH_USE_NEON)
endif()
set_target_properties(soundtouch PROPERTIES POSITION_INDEPENDENT_CODE ON)

# Acordes: Chordino / NNLS-Chroma (GPL-2.0+) + Vamp Plugin SDK (tipo MIT), bash tools/fetch_chordino.sh.
# Solo lo que usa Chordino (sin NNLSChroma/Tuning ni el cargador de plugins) y sin Boost (parche).
set(NNLS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/third_party/nnls-chroma")
set(VAMP_DIR "${CMAKE_CURRENT_SOURCE_DIR}/third_party/vamp-plugin-sdk")
if(NOT EXISTS "${NNLS_DIR}/Chordino.cpp" OR NOT EXISTS "${VAMP_DIR}/vamp-sdk/Plugin.h")
  message(FATAL_ERROR "No está Chordino: ejecuta bash engine/tools/fetch_chordino.sh")
endif()
enable_language(C)
add_library(chordino STATIC
  ${NNLS_DIR}/Chordino.cpp ${NNLS_DIR}/NNLSBase.cpp ${NNLS_DIR}/chromamethods.cpp
  ${NNLS_DIR}/viterbi.cpp ${NNLS_DIR}/nnls.c
  ${VAMP_DIR}/src/vamp-hostsdk/PluginInputDomainAdapter.cpp
  ${VAMP_DIR}/src/vamp-hostsdk/PluginWrapper.cpp
  ${VAMP_DIR}/src/vamp-hostsdk/RealTime.cpp)
target_include_directories(chordino PUBLIC "${NNLS_DIR}" "${VAMP_DIR}")
target_compile_definitions(chordino PRIVATE OPENSTEMS_NO_BOOST
  PUBLIC _VAMP_PLUGIN_IN_HOST_NAMESPACE)  # plugin enlazado dentro del host
target_compile_options(chordino PRIVATE -O2 -w)
set_target_properties(chordino PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(openstems_chords STATIC src/chords.cpp)
target_include_directories(openstems_chords PUBLIC include)
target_link_libraries(openstems_chords PUBLIC chordino)
set_target_properties(openstems_chords PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_compile_options(openstems_chords PRIVATE -Wall -Wextra)

# Letra: whisper.cpp + ggml (MIT, bash tools/fetch_whisper.sh), estático y sin OpenMP (ggml trae su
# propio grupo de hilos; así no hace falta libomp.so). En arm64 se compila para ARMv8.2-A con
# producto escalar y fp16 (gama media-alta desde ~2018); los ARMv8.0 (Cortex-A53/A73) no lo cargarían.
set(WHISPER_DIR "${CMAKE_CURRENT_SOURCE_DIR}/third_party/whisper.cpp")
if(NOT EXISTS "${WHISPER_DIR}/include/whisper.h")
  message(FATAL_ERROR "No está whisper.cpp: ejecuta bash engine/tools/fetch_whisper.sh")
endif()
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)  # su option() pisaría una variable normal
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
if(ANDROID)
  set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
  if(ANDROID_ABI STREQUAL "arm64-v8a")
    set(GGML_CPU_ARM_ARCH "armv8.2-a+dotprod+fp16" CACHE STRING "" FORCE)
  endif()
endif()
add_subdirectory(${WHISPER_DIR} whisper EXCLUDE_FROM_ALL)

# Lo que carga la app (dart:ffi): solo exporta la API C de openstems_c.h
# Carga de audio: lector WAV propio + MediaCodec del NDK en Android
add_library(openstems_audio STATIC src/audio.cpp src/mixer.cpp)
target_link_libraries(openstems_audio PUBLIC openstems_stft PRIVATE soundtouch)
set_target_properties(openstems_audio PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_compile_options(openstems_audio PRIVATE -Wall -Wextra)
if(ANDROID)
  target_sources(openstems_audio PRIVATE src/decode_android.cpp)
  target_link_libraries(openstems_audio PUBLIC mediandk)
endif()

add_library(openstems SHARED src/c_api.cpp src/player_api.cpp src/chords_api.cpp
  src/beats_api.cpp src/lyrics_api.cpp)
target_link_libraries(openstems PRIVATE openstems_engine openstems_audio openstems_chords whisper)
if(ANDROID)
  target_link_libraries(openstems PRIVATE aaudio)
endif()
target_compile_options(openstems PRIVATE -Wall -Wextra)
set_target_properties(openstems PROPERTIES
  BUILD_RPATH "${ORT_LIB_DIR}")
# whisper/ggml marcan su API como visible: sin esto la .so exportaría también sus símbolos.
target_link_options(openstems PRIVATE "-Wl,--exclude-libs,ALL")
if(ANDROID)
  # Páginas de 16 KB (obligatorio en Google Play para Android 15+)
  target_link_options(openstems PRIVATE "-Wl,-z,max-page-size=16384" "-Wl,--gc-sections")
endif()

if(OPENSTEMS_BUILD_TESTS)
  enable_testing()
  set(WEIGHTS ${CMAKE_CURRENT_SOURCE_DIR}/../models/weights)
  set(REF ${WEIGHTS}/test/stft_ref)
  set(SONG_REF ${WEIGHTS}/test/song_ref)

  foreach(t stft resample separate track capi audio mixer chords beats lyrics wavbad)
    add_executable(test_${t} tests/test_${t}.cpp)
    set_target_properties(test_${t} PROPERTIES BUILD_RPATH "${ORT_LIB_DIR};$<TARGET_FILE_DIR:openstems>")
  endforeach()
  target_link_libraries(test_stft PRIVATE openstems_stft)
  target_link_libraries(test_resample PRIVATE openstems_stft)
  target_link_libraries(test_separate PRIVATE openstems_engine)
  target_link_libraries(test_track PRIVATE openstems_engine)
  target_link_libraries(test_capi PRIVATE openstems)
  target_include_directories(test_capi PRIVATE include)
  target_link_libraries(test_audio PRIVATE openstems)
  target_include_directories(test_audio PRIVATE include)
  target_link_libraries(test_mixer PRIVATE openstems_audio openstems)
  target_link_libraries(test_wavbad PRIVATE openstems_audio openstems)
  target_include_directories(test_wavbad PRIVATE include)
  target_link_libraries(test_chords PRIVATE openstems_chords openstems_audio openstems)
  target_link_libraries(test_beats PRIVATE openstems_engine openstems)
  target_link_libraries(test_lyrics PRIVATE openstems)
  target_include_directories(test_lyrics PRIVATE include)

  if(NOT ANDROID)  # en Android se ejecutan con tools/android_test.sh
    add_test(NAME stft COMMAND test_stft ${REF})
    add_test(NAME resample COMMAND test_resample ${WEIGHTS}/test/resample_ref)
    add_test(NAME separate_fp32 COMMAND test_separate ${WEIGHTS}/htdemucs.onnx ${REF} 4 60)
    # Lo que se distribuye: .ort sin optimizar (models/export/to_ort.py)
    add_test(NAME separate_fp16w COMMAND test_separate ${WEIGHTS}/ort/htdemucs_fp16w.ort ${REF} 4 60)
    add_test(NAME separate_int8 COMMAND test_separate ${WEIGHTS}/ort/htdemucs_int8_matmul.ort ${REF} 4 30)
    add_test(NAME track_fp16w COMMAND test_track ${WEIGHTS}/ort/htdemucs_fp16w.ort ${SONG_REF} 4 60)
    add_test(NAME capi_fp16w COMMAND test_capi ${WEIGHTS}/ort/htdemucs_fp16w.ort ${SONG_REF}
             ${CMAKE_CURRENT_BINARY_DIR}/capi_out 4 40)
    add_test(NAME capi_cascade_6s COMMAND test_capi ${WEIGHTS}/ort/htdemucs_fp16w.ort
             ${WEIGHTS}/test/song_ref_6s ${CMAKE_CURRENT_BINARY_DIR}/capi_out_6s 4 40 1 1 0.25
             ${WEIGHTS}/ort/htdemucs_6s_fp16w.ort)
    add_test(NAME mixer COMMAND test_mixer ${CMAKE_CURRENT_BINARY_DIR}/mixer_tmp)
    add_test(NAME wav_malformado COMMAND test_wavbad ${CMAKE_CURRENT_BINARY_DIR})
    add_test(NAME audio_wav COMMAND test_audio ${WEIGHTS}/test/audio_ref wav)
    add_test(NAME chords_synth COMMAND test_chords)
    add_test(NAME chords_capi COMMAND test_chords --capi ${CMAKE_CURRENT_BINARY_DIR}/capi_out)
    file(MAKE_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/capi_out)
    # Pulsos: models/export/export_beat_this.py + make_beats_ref.py (Jericó, 3:26)
    add_test(NAME beats_small0 COMMAND test_beats ${WEIGHTS}/beat_this/beat_this_small0.onnx
             ${WEIGHTS}/test/beats_ref small0)
    add_test(NAME beats_final0 COMMAND test_beats ${WEIGHTS}/beat_this/beat_this_final0.onnx
             ${WEIGHTS}/test/beats_ref final0)
    add_test(NAME beats_final0_fp16w COMMAND test_beats ${WEIGHTS}/ort/beat_this_final0_fp16w.ort
             ${WEIGHTS}/test/beats_ref final0)
    add_test(NAME beats_short COMMAND test_beats ${WEIGHTS}/ort/beat_this_final0_fp16w.ort
             ${WEIGHTS}/test/beats_ref_short final0)
    add_test(NAME beats_capi COMMAND test_beats --capi ${WEIGHTS}/ort/beat_this_final0_fp16w.ort
             ${WEIGHTS}/test/beats_ref final0 ${CMAKE_CURRENT_BINARY_DIR}/beats_out)
    file(MAKE_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/beats_out)
    # Letra: voz separada de Jericó en test/lyrics_ref/vocals.wav (no va a git)
    add_test(NAME lyrics_capi COMMAND test_lyrics ${WEIGHTS}/whisper/ggml-small-q5_1.bin
             ${WEIGHTS}/test/lyrics_ref ${CMAKE_CURRENT_BINARY_DIR}/lyrics_out)
    file(MAKE_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/lyrics_out)
    # Voz en español con 30 s de intro en silencio, en test/lyrics_intro_ref/vocals.wav (no va a git)
    add_test(NAME lyrics_intro COMMAND test_lyrics --intro ${WEIGHTS}/whisper/ggml-small-q5_1.bin
             ${WEIGHTS}/test/lyrics_intro_ref ${CMAKE_CURRENT_BINARY_DIR}/lyrics_intro_out)
    file(MAKE_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/lyrics_intro_out)
  endif()
endif()
