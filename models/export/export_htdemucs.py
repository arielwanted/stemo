"""Exporta el núcleo de HTDemucs a ONNX y verifica que coincide con PyTorch.

El ONNX contiene solo la red neuronal. STFT / iSTFT quedan fuera
(en la app las hará el motor nativo), porque ONNX no las exporta bien.

  entrada  mix  [1, 2, L]           audio estéreo, L = segmento fijo (7.8 s)
  entrada  mag  [1, 4, 2048, T]     STFT de mix, real/imag como canales (CaC)
  salida   spec [1, 4, 4, 2048, T]  espectro de cada fuente (CaC)
  salida   wave [1, 4, 2, L]        rama temporal de cada fuente

  fuente_final = iSTFT(spec) + wave

Uso:  .venv/bin/python export_htdemucs.py [--out ../weights/htdemucs.onnx]
"""

import argparse
import copy
import os
import resource
import time

import numpy as np
import onnxruntime as ort
import torch
from demucs.pretrained import get_model
import torch.nn.functional as F
from einops import rearrange


class ChunkedMHA(torch.nn.Module):
    """nn.MultiheadAttention (batch_first, sin máscaras) con las consultas por bloques.

    Mismo resultado, pero nunca materializa la matriz de atención completa
    [heads, Lq, Lk] (231 MB en htdemucs): solo [heads, chunk, Lk].
    """

    def __init__(self, mha, chunk):
        super().__init__()
        assert mha.batch_first and mha._qkv_same_embed_dim
        self.h, self.e, self.chunk = mha.num_heads, mha.embed_dim, chunk
        self.w, self.b = mha.in_proj_weight, mha.in_proj_bias
        self.out_proj = mha.out_proj

    def forward(self, q, k, v, attn_mask=None, key_padding_mask=None, need_weights=False, **_):
        assert attn_mask is None and key_padding_mask is None
        B, Lq, E = q.shape
        Lk, h, d = k.shape[1], self.h, self.e // self.h
        wq, wk, wv = self.w.chunk(3)
        bq, bk, bv = self.b.chunk(3)
        q = F.linear(q, wq, bq).view(B, Lq, h, d).transpose(1, 2) * (d ** -0.5)
        k = F.linear(k, wk, bk).view(B, Lk, h, d).transpose(1, 2)
        v = F.linear(v, wv, bv).view(B, Lk, h, d).transpose(1, 2)
        outs = []
        for s in range(0, Lq, self.chunk):  # bucle desenrollado al exportar
            a = torch.softmax(q[:, :, s:s + self.chunk] @ k.transpose(-1, -2), dim=-1)
            outs.append(a @ v)
        o = torch.cat(outs, dim=2).transpose(1, 2).reshape(B, Lq, E)
        return self.out_proj(o), None


def chunk_attention(model, chunk):
    for name, mod in list(model.named_modules()):
        for cname, child in list(mod.named_children()):
            if isinstance(child, torch.nn.MultiheadAttention):
                setattr(mod, cname, ChunkedMHA(child, chunk))


class ChunkedConv2d(torch.nn.Module):
    """Conv2d kxk (stride 1) calculada por franjas de la dimensión H con solape.

    Mismo resultado; el búfer im2col de la CPU baja de ~300 MB a ~300/parts MB
    en los decoders de htdemucs (Conv2d 3x3 sobre mapas de 512x336).
    """

    def __init__(self, conv, parts):
        super().__init__()
        assert conv.stride == (1, 1) and conv.groups == 1
        self.conv, self.parts = conv, parts
        self.ph, self.pw = conv.padding
        self.halo = (conv.kernel_size[0] - 1) * conv.dilation[0]

    def forward(self, x):
        c = self.conv
        x = F.pad(x, (self.pw, self.pw, self.ph, self.ph))
        H = x.shape[2] - self.halo
        step = -(-H // self.parts)
        outs = [F.conv2d(x[:, :, s:min(s + step, H) + self.halo], c.weight, c.bias, 1, 0, c.dilation)
                for s in range(0, H, step)]
        return torch.cat(outs, dim=2)


def chunk_convs(model, parts, min_kernel=3):
    for mod in list(model.modules()):
        for cname, child in list(mod.named_children()):
            if (isinstance(child, torch.nn.Conv2d) and min(child.kernel_size) >= min_kernel
                    and child.stride == (1, 1) and child.groups == 1):
                setattr(mod, cname, ChunkedConv2d(child, parts))


class ChunkedDConv(torch.nn.Module):
    """DConv aplicada por lotes de filas de frecuencia (dim 0).

    En la rama de frecuencia DConv recibe [B*Fr, C, T] y cada fila es
    independiente (GroupNorm(1, C) normaliza por fila), así que dividir
    por dim 0 da el mismo resultado con una fracción de la memoria.
    """

    def __init__(self, dconv, parts):
        super().__init__()
        self.dconv, self.parts = dconv, parts

    def forward(self, x):
        n = x.shape[0]
        if n < self.parts:
            return self.dconv(x)
        step = -(-n // self.parts)
        return torch.cat([self.dconv(x[s:s + step]) for s in range(0, n, step)], dim=0)


def chunk_dconvs(model, parts):
    from demucs.demucs import DConv
    for mod in list(model.modules()):
        for cname, child in list(mod.named_children()):
            if isinstance(child, DConv):
                for sub in child.modules():  # solo vale si no hay LSTM/atención entre filas
                    assert not isinstance(sub, (torch.nn.LSTM, torch.nn.MultiheadAttention))
                setattr(mod, cname, ChunkedDConv(child, parts))


class HTDemucsCore(torch.nn.Module):
    """Copia de HTDemucs.forward sin _spec/_magnitude/_mask/_ispec."""

    def __init__(self, m):
        super().__init__()
        self.m = m

    def forward(self, mix, mag):
        m = self.m
        x = mag
        B, C, Fq, T = x.shape
        mean = x.mean(dim=(1, 2, 3), keepdim=True)
        std = x.std(dim=(1, 2, 3), keepdim=True)
        x = (x - mean) / (1e-5 + std)

        xt = mix
        meant = xt.mean(dim=(1, 2), keepdim=True)
        stdt = xt.std(dim=(1, 2), keepdim=True)
        xt = (xt - meant) / (1e-5 + stdt)

        saved, saved_t, lengths, lengths_t = [], [], [], []
        for idx, encode in enumerate(m.encoder):
            lengths.append(x.shape[-1])
            inject = None
            if idx < len(m.tencoder):
                lengths_t.append(xt.shape[-1])
                tenc = m.tencoder[idx]
                xt = tenc(xt)
                if not tenc.empty:
                    saved_t.append(xt)
                else:
                    inject = xt
            x = encode(x, inject)
            if idx == 0 and m.freq_emb is not None:
                frs = torch.arange(x.shape[-2], device=x.device)
                emb = m.freq_emb(frs).t()[None, :, :, None].expand_as(x)
                x = x + m.freq_emb_scale * emb
            saved.append(x)

        if m.crosstransformer:
            if m.bottom_channels:
                b, c, f, t = x.shape
                x = rearrange(x, "b c f t-> b c (f t)")
                x = m.channel_upsampler(x)
                x = rearrange(x, "b c (f t)-> b c f t", f=f)
                xt = m.channel_upsampler_t(xt)
            x, xt = m.crosstransformer(x, xt)
            if m.bottom_channels:
                x = rearrange(x, "b c f t-> b c (f t)")
                x = m.channel_downsampler(x)
                x = rearrange(x, "b c (f t)-> b c f t", f=f)
                xt = m.channel_downsampler_t(xt)

        for idx, decode in enumerate(m.decoder):
            skip = saved.pop(-1)
            x, pre = decode(x, skip, lengths.pop(-1))
            offset = m.depth - len(m.tdecoder)
            if idx >= offset:
                tdec = m.tdecoder[idx - offset]
                length_t = lengths_t.pop(-1)
                if tdec.empty:
                    pre = pre[:, :, 0]
                    xt, _ = tdec(pre, None, length_t)
                else:
                    xt, _ = tdec(xt, saved_t.pop(-1), length_t)

        S = len(m.sources)
        x = x.view(B, S, -1, Fq, T)
        x = x * std[:, None] + mean[:, None]
        xt = xt.view(B, S, -1, mix.shape[-1])
        xt = xt * stdt[:, None] + meant[:, None]
        return x, xt


def pre(m, mix):
    """Lo que hará el motor nativo antes del ONNX."""
    return m._magnitude(m._spec(mix))


def post(m, spec, wave):
    """Lo que hará el motor nativo después del ONNX."""
    zout = m._mask(None, spec)
    return m._ispec(zout, wave.shape[-1]) + wave


def test_signal(n, sr):
    """Señal tipo música (acordes + percusión + ruido); no hace falta audio real."""
    t = np.arange(n) / sr
    rng = np.random.default_rng(0)
    sig = sum(np.sin(2 * np.pi * f * t) for f in (110, 220, 277, 330, 440)) * 0.08
    kick = np.exp(-((t % 0.5) * 30)) * np.sin(2 * np.pi * 55 * t) * 0.5
    noise = rng.standard_normal(n) * 0.02
    left, right = sig + kick + noise, sig * 0.9 + kick + noise
    return torch.tensor(np.stack([left, right])[None], dtype=torch.float32)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default="htdemucs", help="htdemucs (4 pistas) o htdemucs_6s (6 pistas)")
    ap.add_argument("--out", default=None, help="por defecto ../weights/<model>.onnx")
    ap.add_argument("--chunk", type=int, default=384, help="bloque de consultas en la atención (0 = sin bloques)")
    ap.add_argument("--conv-parts", type=int, default=4, help="franjas para Conv2d 3x3 (0 = sin dividir)")
    ap.add_argument("--dconv-parts", type=int, default=8, help="lotes de frecuencia en DConv (0 = sin dividir)")
    args = ap.parse_args()
    out = os.path.abspath(args.out or os.path.join(os.path.dirname(__file__), "..", "weights", f"{args.model}.onnx"))
    os.makedirs(os.path.dirname(out), exist_ok=True)

    bag = get_model(args.model)
    if hasattr(bag, "models"):
        # Un bolsa con varios modelos no se puede exportar como uno solo.
        assert len(bag.models) == 1 and all(w == 1 for w in bag.weights[0]), bag.weights
    m = (bag.models[0] if hasattr(bag, "models") else bag).cpu().eval()
    L = int(m.segment * m.samplerate)
    assert L == 343980 and m.nfft == 4096 and m.hop_length == 1024, "el motor espera segmento y STFT de htdemucs"
    print(f"fuentes={m.sources} sr={m.samplerate} segmento={L} muestras ({L / m.samplerate:.2f} s)")

    mix = test_signal(L, m.samplerate)
    core = HTDemucsCore(copy.deepcopy(m)).eval()
    if args.chunk:
        chunk_attention(core, args.chunk)  # ref sigue usando el modelo original
    if args.conv_parts:
        chunk_convs(core, args.conv_parts)
    if args.dconv_parts:
        chunk_dconvs(core, args.dconv_parts)
    with torch.no_grad():
        ref = m(mix)                        # modelo original completo
        mag = pre(m, mix)
        spec_t, wave_t = core(mix, mag)
        split = post(m, spec_t, wave_t)     # dividido, todo en PyTorch
    print(f"mag={tuple(mag.shape)} spec={tuple(spec_t.shape)} wave={tuple(wave_t.shape)}")
    print(f"[1] división PyTorch vs original: max|dif|={(split - ref).abs().max():.2e}")

    t0 = time.time()
    torch.onnx.export(core, (mix, mag), out, input_names=["mix", "mag"],
                      output_names=["spec", "wave"], opset_version=17, dynamo=False)
    print(f"[2] exportado en {time.time() - t0:.1f}s -> {out} ({os.path.getsize(out) / 1e6:.1f} MB)")

    so = ort.SessionOptions()
    so.intra_op_num_threads = 4  # parecido a un móvil
    sess = ort.InferenceSession(out, so, providers=["CPUExecutionProvider"])
    feed = {"mix": mix.numpy(), "mag": mag.numpy()}
    sess.run(None, feed)  # calentamiento
    t0 = time.time()
    spec_o, wave_o = sess.run(None, feed)
    dt = time.time() - t0
    with torch.no_grad():
        onnx_full = post(m, torch.from_numpy(spec_o), torch.from_numpy(wave_o))
    err = (onnx_full - ref).abs().max().item()
    snr = 10 * np.log10((ref ** 2).sum().item() / max(((onnx_full - ref) ** 2).sum().item(), 1e-20))
    print(f"[3] ONNX Runtime vs original: max|dif|={err:.2e}  SNR={snr:.1f} dB")
    print(f"[4] CPU 4 hilos: {dt:.2f}s por segmento de {L / m.samplerate:.1f}s "
          f"-> ~{dt * 240 / (L / m.samplerate):.0f}s por canción de 4 min (PC, sin solape)")
    print(f"    memoria pico del proceso: {resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024:.0f} MB")
    print("OK" if snr > 60 else "REVISAR: diferencia demasiado grande")


if __name__ == "__main__":
    main()
