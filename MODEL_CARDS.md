# Fichas de los modelos

## HTDemucs (Hybrid Transformer Demucs)

- **Autores:** Simon Rouard, Francisco Massa, Alexandre Défossez (Meta AI).
- **Artículo:** «Hybrid Transformers for Music Source Separation», ICASSP 2023.
- **Licencia:** MIT (código y pesos preentrenados).
- **Pesos de origen:** `htdemucs` de `demucs` 4.1.0 (`demucs.pretrained.get_model("htdemucs")`).
- **Entrenamiento (según los autores):** MUSDB18-HQ más 800 canciones adicionales.
- **Fuentes que separa:** batería, bajo, otros, voz (en ese orden en la salida).

### Qué contiene el ONNX

Solo la red neuronal. La STFT y la iSTFT las hace el motor nativo de la app.

| Tensor | Forma | Descripción |
|---|---|---|
| entrada `mix` | `[1, 2, 343980]` | audio estéreo, 7,8 s a 44,1 kHz |
| entrada `mag` | `[1, 4, 2048, 336]` | STFT de `mix`, real/imag como canales |
| salida `spec` | `[1, 4, 4, 2048, 336]` | espectro de cada fuente |
| salida `wave` | `[1, 4, 2, 343980]` | rama temporal de cada fuente |

Fuente final = iSTFT(`spec`) + `wave`. El audio de otra frecuencia se remuestrea a 44,1 kHz antes de separar.

### Cambios respecto al original

Para bajar la RAM pico de 2,6 GB a ~1,55 GB, la atención, las Conv2d 3×3 y las DConv se calculan por bloques.
El resultado coincide con PyTorch: SNR 90,6 dB.

### Variantes

| Variante | Tamaño | Calidad frente a fp32 | Uso |
|---|---|---|---|
| `htdemucs_fp16w` | 91,5 MB | Igual (pesos fp16, cálculo fp32) | **Modo normal** |
| `htdemucs_int8_matmul` | 81,6 MB | SNR 35–43 dB; diferencia apenas audible | **Modo rápido** (~13 % más rápido) |
| `htdemucs` (fp32) | 175 MB | Referencia | Solo desarrollo |

Variantes descartadas: fp16 completo (NaN por desbordamiento) e int8 también en las Conv (SNR 6–16 dB).

### Rendimiento medido

- PC, CPU, 4 hilos: 1,38 s por segmento (~43 s por canción de 4 min).
- Teléfonos: pendiente de medir (formato `.ort` + XNNPACK).

### Limitaciones

- Pensado para gama media-alta; en gama baja puede ser muy lento o no funcionar por falta de RAM.
- Restos de un instrumento en otra pista (sobre todo en «otros»), como cualquier separador actual.
- Solo sirve para separar música que el usuario tenga derecho a usar.

### Hashes SHA-256

Los de los archivos `.ort` que descarga la app (fijados en `app/lib/engine/model_store.dart`; los de una exportación local cambian con cada build, así que no se regeneran sin actualizar ahí y en la release):

| Archivo | Bytes | SHA-256 |
|---|---|---|
| `htdemucs_fp16w.ort` | 93049488 | `9f130ca69857a2b2158b79a0fc83474735ef63ca373086c5cbac9f2b06be5ad0` |
| `htdemucs_6s_fp16w.ort` | 62437856 | `5b8b99b1f0193a2c50132e0f45101f5494a6934863bdacbc75d4cedc3eb7820a` |
| `htdemucs_int8_matmul.ort` | 82575872 | `b85f1927668b81da543cf29523ffbf2f8a04a80d45ba612b5ec22aa5a981b26a` |
| `beat_this_final0_fp16w.ort` | 43332488 | `9166dc1685b3d5f1620429c5a92d4bb7be198bdd26801b929b403277b92399fc` |

## Beat This! (pulsos y tiempos fuertes)

- **Autores:** Francesco Foscarin, Jan Schlüter, Gerhard Widmer (CPJKU, JKU Linz), ISMIR 2024.
- **Licencia:** MIT, código y pesos. Repositorio `CPJKU/beat_this`, commit `b95c8ab`; checkpoint `final0`.
- **Qué hace:** log-mel de la mezcla (mono, 22 050 Hz, 50 cuadros/s) → logits de pulso y de tiempo fuerte por cuadro.

### Qué contiene el ONNX

Solo la red (20,3 M parámetros): `spect` (1, T, 128) → `beat`, `downbeat` (1, T), con T dinámico. El motor hace el
log-mel (`beat_log_mel`), el troceo en fragmentos de 1500 cuadros con borde 6 («keep_first») y el posproceso
«minimal» (máximos locales ±70 ms con logit > 0, picos vecinos fundidos, tiempo fuerte al pulso más cercano),
igual que `beat_this.inference.Audio2Beats`. Sin el DBN de madmom.

### Variantes

| Variante | Tamaño | Frente a PyTorch | Uso |
|---|---|---|---|
| `beat_this_final0_fp16w` | 43 MB | Mismos pulsos (F = 1,000; Δ logit 7,5e-3) | **La que se distribuye** |
| `beat_this_final0` (fp32) | 84 MB | Δ logit 5e-5 | Desarrollo |
| `beat_this_small0` (fp32) | 11 MB | Δ logit 8e-5 | Descartado: en Jericó se salta 76 pulsos (huecos > 1 s) |

### Rendimiento medido (Jericó, 3:26)

- PC, 4 hilos: 5,3 s (fp16w). Xiaomi (Snapdragon 8 Elite), 6 hilos: **7,8 s** (log-mel 0,8 s + red 6,9 s).

### Limitaciones

- Posproceso sin DBN: no impone un tempo constante; en pasajes sin percusión clara puede saltarse pulsos.
- Compás deducido de los tiempos fuertes (no hay etiqueta de compás).

## Whisper small (letra)

- **Autores:** OpenAI (Radford et al., 2022). Conversión a ggml y cuantización q5_1 de whisper.cpp.
- **Licencia:** MIT, código y pesos. Archivo `ggml-small-q5_1.bin` (190 MB, SHA-256 `ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb`).
- **Qué hace:** voz separada (mono, 16 kHz) → texto por segmentos, idioma detectado; con DTW (cabezas de alineación
  `small`, sin flash attention) da el tiempo de cada palabra.
- **Medido:** «Gran Desfile de Jericó» (3:26). PC 4 hilos 32 s; Xiaomi (SM8750) 6 hilos 57 s (8 hilos 64 s), RAM ~510 MB.
  Primera palabra a 9,4 s (la voz entra a los 9 s). Errores típicos de canto: «balsa» por «van a», «madrug» al final.
- **Límites:** en los silencios inventa frases («Subtítulos por la comunidad de Amara.org»): el motor descarta los
  segmentos cuya voz no pasa de -20 dB respecto a la voz cantada ni de -50 dBFS. `base` (60 MB) es 2× más rápido pero
  junta versos y se equivoca más; `medium` no se probó (tamaño).
