<p align="center"><img src="docs/icono.svg" width="128" alt="Stemo"></p>

# Stemo

[English](README.md) · **Español**

App Android **libre y gratuita** que separa una canción en pistas (voz, batería, bajo y otros) **en tu propio teléfono**,
para practicar con ellas: silenciar o subir cada pista y cambiar el tempo y el tono.
Y también para **tocar en vivo con secuencias** (pistas de acompañamiento) y metrónomo en tus auriculares.

Una alternativa gratuita a apps como Moises. Stemo es un proyecto independiente, sin relación con Moises.

<p align="center">
  <img src="docs/capturas/stemo-1-canciones.png" width="23%" alt="Tus canciones">
  <img src="docs/capturas/stemo-2-mezcla.png" width="23%" alt="Mezcla">
  <img src="docs/capturas/stemo-3-letra.png" width="23%" alt="Letra con acordes">
  <img src="docs/capturas/stemo-4-acordes.png" width="23%" alt="Acordes por compás">
  <img src="docs/capturas/stemo-5-diagramas.png" width="23%" alt="Diagramas de guitarra">
  <img src="docs/capturas/stemo-6-envivo.png" width="23%" alt="En vivo: salida dividida">
  <img src="docs/capturas/stemo-7-opciones.png" width="23%" alt="Opciones de la canción">
</p>

## Principios

- **Todo en el teléfono.** La canción no sale nunca del dispositivo: sin servidor, sin cuenta, sin anuncios.
- **Código abierto de verdad.** GPL-3.0: cualquiera puede usarla, estudiarla y mejorarla, pero nadie
  puede publicar una versión cerrada.
- **Modelos de acceso abierto.** La separación usa [HTDemucs](https://github.com/facebookresearch/demucs) (MIT).

## Qué hace

- Separa una canción en **4 pistas** (voz, batería, bajo, otros) o en **6** con el modo Completo (añade guitarra y piano).
- Mezclador con silencio/solo/volumen por pista, **tempo y tono** sin cambiar el otro, bucles y metrónomo siguiendo los pulsos reales.
- **Exportar en WAV**: la mezcla tal como suena, o las pistas sueltas, en la carpeta que elijas.
- Aviso antes de separar en teléfonos con poca memoria.
- **Acordes** con diagramas y **letra** con tiempos.
- Cada canción **recuerda su mezcla**: volúmenes, silencios, tempo y tono.
- **Abrir canciones ya separadas** desde una carpeta (voz, batería, bajo y otros; guitarra y piano opcionales).
  Admite audios como MP3 o WAV; la app los convierte al importar.
- **Secuencias multipista:** abre una carpeta con las pistas de una canción (de 2 a 32), con sus
  nombres y su propia mezcla. Las pistas de clic y guía empiezan en 0 para el público.

## Tocar en vivo con secuencias

Usa Stemo como **reproductor de secuencias** (multipistas, *backing tracks*) en el ensayo, en la iglesia o en el escenario:

- **Salida dividida:** por la izquierda, tus auriculares (con el metrónomo); por la derecha, el público, en mono y sin clic.
- Volumen de cada pista **por separado en cada lado**: quita de las salidas lo que va a tocar tu banda.
- La pantalla no se apaga mientras la salida dividida está activada.

Necesitas un cable en Y que separe los canales izquierdo y derecho. Prueba el sonido antes de tocar.

| Modo | Qué hace |
|---|---|
| Rápida | Modelo reducido (int8): ~13 % más rápido, diferencia apenas audible |
| Normal (predeterminado) | HTDemucs, 4 pistas |
| Completo | HTDemucs y después HTDemucs 6s sobre «otros»: 6 pistas |

## Requisitos

La separación es pesada, así que la app está pensada para **teléfonos de gama media-alta** (Android 8.0 o posterior).

| | Recomendado | Mínimo orientativo |
|---|---|---|
| CPU | arm64 de gama media-alta (2021 o posterior) | arm64 |
| RAM | 8 GB | 6 GB (en menos puede fallar) |

**Espacio:** el APK pesa unos 120 MB. Los modelos **no van dentro del APK**: la app los descarga
(Ajustes → Modelos), con reanudación y comprobación SHA-256. Pesan entre 43 y 190 MB cada uno, unos 470 MB todos.
Las canciones separadas ocupan aparte. Detalles en [MODEL_CARDS.md](MODEL_CARDS.md).

En gama baja puede tardar muchos minutos por canción o no llegar a funcionar.

## Instalar

APK en [Releases](../../releases). También estará en Google Play.

## ¿Quieres ser tester?

Google Play exige una prueba cerrada antes de publicar. Si tocas un instrumento y tienes un Android reciente
(arm64, 6 GB de RAM o más), **[rellena este formulario](https://docs.google.com/forms/d/e/1FAIpQLSf67o5iaTAZqMEDOO4m5TRpGRbwb_Kb-J2zJmZQbk-JAz-pQQ/viewform)** con el correo de tu cuenta de Google Play.
Tu correo solo lo ve el autor del proyecto y se usa únicamente para la prueba. Gracias de verdad.

## Estado

En desarrollo. Funciona de punta a punta en el teléfono (separar, mezclar, acordes, letra);
falta medir en más modelos de teléfono.

## Compilar desde el código

Necesitas Linux, Flutter 3.47.7 y el SDK de Android con NDK `28.2.13676358` y CMake `3.22.1`.

```bash
for dep in ort soundtouch chordino whisper; do bash engine/tools/fetch_$dep.sh; done
bash engine/tools/build_android.sh arm64-v8a x86_64
bash engine/tools/copy_jnilibs.sh
cd app && flutter build apk --release
```

Para firmar una release propia crea `app/android/key.properties` (fuera de git).

### Exportar el modelo

```bash
cd models/export
uv venv && uv pip install -r requirements.lock.txt
.venv/bin/python export_htdemucs.py                 # crea y verifica ../weights/htdemucs.onnx
.venv/bin/python quantize_htdemucs.py CANCION.mp3      # variantes fp16w / int8_matmul
```

Los pesos se generan en `models/weights/`, que no se sube al repositorio.

## Estructura

```
app/             app Flutter
engine/          motor nativo C++ (audio, STFT, inferencia)
models/export/   scripts de Python para exportar y cuantizar los modelos
docs/            documentación
```

## Contribuir, seguridad y privacidad

[CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md) · [Política de privacidad](https://doc-hosting.flycricket.io/stemo/fbfd67a0-71f8-47da-ae33-7407fced4ac3/privacy)

## Apoyar el proyecto

Stemo es gratis y lo seguirá siendo. Si te sirve, puedes invitarme a un café en [Ko-fi](https://ko-fi.com/arielwanted).

## Licencia

[GPL-3.0](LICENSE). Bibliotecas y modelos de terceros: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

**Nombre e icono.** La GPL-3.0 cubre el código. No concede derechos sobre el nombre «Stemo» ni sobre su icono, que quedan reservados. Si distribuyes una versión modificada o una compilación propia de esta app, usa otro nombre y otro icono, y no des a entender que es la app oficial ni que cuenta con el respaldo de su autor.
