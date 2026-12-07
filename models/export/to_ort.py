"""Convierte las variantes a distribuir a formato .ort SIN optimizar el grafo.

No usar convert_onnx_models_to_ort ('Fixed'): pliega los Cast fp16->fp32 y guarda los
pesos en fp32 (fp16w: 91 -> 211 MB, RAM pico 1,7 GB). Guardado sin optimizar, el .ort
mantiene el tamaño y en el motor C++ la RAM pico baja a ~650 MB con la misma calidad.

Uso:  .venv/bin/python -I to_ort.py   (escribe ../weights/ort/<variante>.ort)
"""

import os

import onnxruntime as ort

HERE = os.path.dirname(os.path.abspath(__file__))
WEIGHTS = os.path.join(HERE, "..", "weights")
# Rutas relativas a models/weights, sin .onnx; el .ort va a weights/ort/<nombre>.ort.
VARIANTS = ("htdemucs_fp16w", "htdemucs_int8_matmul",
            "htdemucs_6s_fp16w",  # int8 del 6s descartado: other 6,7 dB, piano 22 dB
            "beat_this/beat_this_small0", "beat_this/beat_this_final0",
            "beat_this/beat_this_final0_fp16w")


def main():
    out_dir = os.path.join(WEIGHTS, "ort")
    os.makedirs(out_dir, exist_ok=True)
    for name in VARIANTS:
        so = ort.SessionOptions()
        so.graph_optimization_level = ort.GraphOptimizationLevel.ORT_DISABLE_ALL
        so.optimized_model_filepath = os.path.join(out_dir, f"{os.path.basename(name)}.ort")
        ort.InferenceSession(os.path.join(WEIGHTS, f"{name}.onnx"), so,
                             providers=["CPUExecutionProvider"])
        mb = os.path.getsize(so.optimized_model_filepath) / 1e6
        print(f"{os.path.basename(name)}.ort  {mb:.1f} MB")
    print(f"OK -> {os.path.abspath(out_dir)}")


if __name__ == "__main__":
    main()
