"""Bitrate ladder: how compression level changes what v10 shows, and what spatial deblock (V-64) and added grain do.

Content: a synthetic 640x360 sky (vertical blue-to-pale gradient, two soft cloud bands, faint per-frame grain of
0.45 code, 0.3 px/frame vertical pan), 24 frames at 30 fps. Encoded with libvpx-vp9 (YouTube's codec) at a fixed
constant-quality ladder (CRF 16...63); the realized bits per pixel (bpp = bitrate / (width x height x fps)) is
reported for each rung. Decoded back, then per frame:
  Y (8-bit, limited) -> [variant] -> R'G'B' (BT.709) -> v10 engine (v10_model.engine) -> presentation at H=2.0
  -> on-screen luminance as 10-bit PQ codes (banding is read where the eye reads it).
Variants:
  plain    the decoded frame as is
  V-64     tools/deblock-reference deblock(variant='64'), the reference of the player's spatial deblock
  grain    plain + fresh Gaussian grain of 0.5 code on Y (per frame), standing in for film-grain synthesis
Measures (sky area, 8 px margin):
  banding  CAMBI-style score (banding.py), mean over frames
  grid     mean |step| across 8 px boundaries / mean |step| elsewhere, PQ codes (1 = no block grid)
  flicker  mean |box32(frame t) - box32(frame t-1)| in PQ codes, minus the same for the uncompressed source
           (the pan itself); what is left is low-frequency change the codec or the variant adds
bpp 0.004 is the Caminandes test clip (1.6 Mbps at 3840x2160x50); YouTube 4K VP9 sits near 0.02-0.04.

Run: python3 -I tools/improve-candidates/ladder_study.py  (needs ffmpeg with libvpx-vp9; writes ladder_results.json)
"""
import json
import os
import subprocess
import sys
import tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, '..', 'deblock-reference'))
import banding  # noqa: E402
import v10_model as m  # noqa: E402
from deblock_reference import deblock  # noqa: E402

W, H, FPS, N = 640, 360, 30, 24
CRFS = [16, 30, 40, 48, 56, 63]  # VP9 constant quality; the realized bpp is reported
HEADROOM = 2.0
MARGIN = 8
SEED = 20261215


def make_source():
    rng = np.random.default_rng(SEED)
    frames = []
    yy = np.arange(H + 40)[:, None] / (H + 40)
    xx = np.arange(W)[None, :] / W
    top = np.array([0.30, 0.48, 0.78])
    bottom = np.array([0.70, 0.80, 0.90])
    base = top + (bottom - top) * yy[..., None] ** 0.8
    cloud = (0.10 * np.exp(-((yy - 0.55) / 0.06) ** 2) * (0.6 + 0.4 * np.sin(6.0 * xx + 1.0))
             + 0.06 * np.exp(-((yy - 0.30) / 0.04) ** 2) * (0.5 + 0.5 * np.cos(4.0 * xx)))
    tall = np.clip(base + cloud[..., None] * np.array([1.0, 0.95, 0.85]), 0, 1)
    for t in range(N):
        off = 0.3 * t
        i0 = int(np.floor(off))
        f = off - i0
        img = tall[i0:i0 + H] * (1 - f) + tall[i0 + 1:i0 + 1 + H] * f
        codes = img * 255 + rng.normal(0, 0.45, img.shape[:2])[..., None]
        frames.append(np.clip(np.rint(codes), 0, 255).astype(np.uint8))
    return frames


def encode_decode(frames, crf, workdir):
    path = os.path.join(workdir, f'clip_{crf}.webm')
    raw = b''.join(f.tobytes() for f in frames)
    enc = ['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', f'{W}x{H}', '-r', str(FPS),
           '-i', '-', '-vf', 'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p', '-c:v', 'libvpx-vp9',
           '-crf', str(crf), '-b:v', '0', '-deadline', 'good',
           '-cpu-used', '4', '-row-mt', '1', '-g', '240', '-colorspace', 'bt709', '-color_primaries', 'bt709',
           '-color_trc', 'bt709', '-color_range', 'tv', path]
    subprocess.run(enc, input=raw, check=True)
    size = os.path.getsize(path)
    dec = subprocess.run(['ffmpeg', '-v', 'error', '-i', path, '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-'],
                         check=True, capture_output=True).stdout
    return yuv_frames(dec), size * 8 / (N / FPS) / (W * H * FPS)


def source_yuv(frames):
    raw = b''.join(f.tobytes() for f in frames)
    out = subprocess.run(['ffmpeg', '-v', 'error', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', f'{W}x{H}', '-r',
                          str(FPS), '-i', '-', '-vf', 'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p',
                          '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-'], input=raw, check=True,
                         capture_output=True).stdout
    return yuv_frames(out)


def yuv_frames(buf):
    size = W * H * 3 // 2
    out = []
    for i in range(len(buf) // size):
        a = np.frombuffer(buf[i * size:(i + 1) * size], np.uint8)
        y = a[:W * H].reshape(H, W).astype(float)
        u = a[W * H:W * H * 5 // 4].reshape(H // 2, W // 2).astype(float)
        v = a[W * H * 5 // 4:].reshape(H // 2, W // 2).astype(float)
        out.append((y, u.repeat(2, 0).repeat(2, 1), v.repeat(2, 0).repeat(2, 1)))
    return out


def to_rgb(y, u, v):
    yn = (y - 16) / 219
    cb, cr = (u - 128) / 224, (v - 128) / 224
    r = yn + 1.5748 * cr
    g = yn - 0.1873 * cb - 0.4681 * cr
    b = yn + 1.8556 * cb
    return np.clip(np.stack([r, g, b], -1), 0, 1)


def screen_pq(rgb_signal):
    out = m.engine(rgb_signal, state=(1.0, 0.01, 0.1125), colour=False)
    shown = m.present(out, m.presentation_peak(), HEADROOM)
    nits = np.maximum(shown @ m.L2020, 0) * m.WHITE
    return np.rint(m.pq_encode(nits / 10000.0) * 1023)


def box(a, size=32):
    return banding.box_sum(a, size) / banding.box_sum(np.ones(a.shape), size)


def grid_ratio(img):
    s = img[MARGIN:-MARGIN, MARGIN:-MARGIN]
    dx = np.abs(np.diff(s, axis=1))
    dy = np.abs(np.diff(s, axis=0))
    xs = (np.arange(MARGIN, MARGIN + dx.shape[1]) + 1) % 8 == 0
    ys = (np.arange(MARGIN, MARGIN + dy.shape[0]) + 1) % 8 == 0
    on = np.concatenate([dx[:, xs].ravel(), dy[ys, :].ravel()]).mean()
    off = np.concatenate([dx[:, ~xs].ravel(), dy[~ys, :].ravel()]).mean()
    return float(on / max(off, 1e-9))


def measure(pq_frames, src_flicker=None):
    band = [banding.banding_score(f[MARGIN:-MARGIN, MARGIN:-MARGIN])[0] for f in pq_frames[::3]]
    grid = [grid_ratio(f) for f in pq_frames]
    lows = [box(f) for f in pq_frames]
    fl = [float(np.abs(a - b)[MARGIN:-MARGIN, MARGIN:-MARGIN].mean()) for a, b in zip(lows[1:], lows[:-1])]
    flick = float(np.mean(fl))
    r = {'banding': float(np.mean(band)), 'grid': float(np.mean(grid)), 'flicker_raw': flick}
    if src_flicker is not None:
        r['flicker'] = flick - src_flicker
    return r


def variant_frames(yuv, name, rng):
    out = []
    for y, u, v in yuv:
        if name == 'V-64':
            y = deblock(np.rint(y), variant='64')
        elif name == 'grain':
            y = y + rng.normal(0, 0.5, y.shape)
        out.append(screen_pq(to_rgb(y, u, v)))
    return out


def main():
    frames = make_source()
    results = {'setup': dict(w=W, h=H, fps=FPS, frames=N, headroom=HEADROOM, seed=SEED), 'rows': []}
    src = measure([screen_pq(to_rgb(*f)) for f in source_yuv(frames)])
    src['flicker'] = 0.0
    results['source'] = src
    print(f"source (uncompressed 8-bit): banding {src['banding']:.4f} grid {src['grid']:.3f}", flush=True)
    with tempfile.TemporaryDirectory() as work:
        for crf in CRFS:
            yuv, real_bpp = encode_decode(frames, crf, work)
            for name in ('plain', 'V-64', 'grain'):
                rng = np.random.default_rng(SEED + 1)
                r = measure(variant_frames(yuv, name, rng), src['flicker_raw'])
                r.update(crf=crf, bpp=real_bpp, variant=name)
                results['rows'].append(r)
                print(f"crf {crf:2d} bpp {real_bpp:.4f} {name:6s} banding {r['banding']:.4f} grid {r['grid']:.3f} "
                      f"flicker {r['flicker']:+.4f}", flush=True)
    json.dump(results, open(os.path.join(HERE, 'ladder_results.json'), 'w'), indent=1)


if __name__ == '__main__':
    main()
