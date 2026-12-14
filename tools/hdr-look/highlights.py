"""Highlight-only candidates: keep v10's midtones exactly, make the bright end look more like HDR.

Why. On the Mac (EDR headroom 2.0) the blind viewing scored today's v10 4, fit 0.5 3 and fit 0.75 2: lowering the
whole picture to make room for highlights looked worse than v10 itself. So every candidate here leaves pixels that
are not locally bright untouched and works only inside the room v10 already uses (up to the screen's headroom H).

All candidates run in the presentation pass, on v10's engine output, before the existing shoulder
(mapEDRLuminance, mastering = v10 peak, display = H). They need a coarse local brightness ("base"): the mean
log2 luminance over a grid of BASE_ROWS rows (block means), smoothed with two 3x3 tent passes and read back with
bilinear filtering. That is cheap on the GPU (one small texture per frame) and the same at any resolution.

- pop: a pixel that is clearly brighter than its surroundings (r = log2 y - base above R0..R1) and bright enough
  (y above Y0..Y1) gets up to POP_STOPS more before the shoulder. Lamps, sun glints, lit edges and small specular
  spots rise toward H; flat areas, faces and midtones keep v10's value. Works in dark scenes too, where v10's
  highlights never reach the shoulder.
- detail: inside bright regions (base above 0.7) the shoulder is applied to the base only and the local contrast
  (y / 2^base) is put back, so texture in snow and clouds is not flattened by the shoulder. Midtones: identical
  (the shoulder is the identity below 1).
- pop+detail: both.
- shoulder3: the shoulder maps v10's range only up to 3.0 (instead of the v10 peak 5.38) into H; the top 0.85
  stop of v10's highlights clip, and what is left keeps more contrast. Midtones identical.

Command line:  python3 -I tools/hdr-look/highlights.py [REPO] [--quick]
writes results/hdr-look/highlights.json and highlights_preview_H2.png (+ crops), and prints a table.
"""
import json
import os
import sys
import time

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import looks as L  # noqa: E402
import study as S  # noqa: E402
import v10_model as m  # noqa: E402

BASE_ROWS = 34          # coarse grid height for the local base (about 16 px rows at 540 p, 64 px at 2160 p)
POP_STOPS = 1.0         # largest extra gain for a clearly locally-bright pixel, in stops (before the shoulder)
R0, R1 = 0.35, 1.25     # log2 ratio to the local base where the pop weight goes 0 -> 1
Y0, Y1 = 0.30, 0.80     # absolute brightness (1 = SDR white) where the pop weight goes 0 -> 1
DETAIL_FROM = (0.7, 1.0)  # base brightness where the detail step fades in
SHOULDER_TOP = 3.0
CANDIDATES = ('v10', 'pop', 'detail', 'pop+detail', 'shoulder3')
H = 2.0


def tent(a):
    p = np.pad(a, 1, mode='edge')
    rows = (p[:-2] + 2 * p[1:-1] + p[2:]) / 4
    return (rows[:, :-2] + 2 * rows[:, 1:-1] + rows[:, 2:]) / 4


def local_base(lum, rows=BASE_ROWS):
    """Coarse local mean of log2 luminance, bilinear at every pixel (the GPU version: block-mean texture of
    `rows` rows, two tent passes, linear sampler)."""
    h, w = lum.shape
    gh = rows
    gw = max(1, int(round(rows * w / h)))
    lg = np.log2(np.maximum(lum, 1e-4))
    yi = np.minimum((np.arange(h) * gh) // h, gh - 1)
    xi = np.minimum((np.arange(w) * gw) // w, gw - 1)
    sums = np.zeros((gh, gw))
    cnt = np.zeros((gh, gw))
    np.add.at(sums, (yi[:, None], xi[None, :]), lg)
    np.add.at(cnt, (yi[:, None], xi[None, :]), 1)
    g = tent(tent(sums / np.maximum(cnt, 1)))
    fy = np.clip((np.arange(h) + 0.5) / h * gh - 0.5, 0, gh - 1)
    fx = np.clip((np.arange(w) + 0.5) / w * gw - 0.5, 0, gw - 1)
    y0 = np.minimum(fy.astype(int), max(gh - 2, 0))
    x0 = np.minimum(fx.astype(int), max(gw - 2, 0))
    y1, x1 = np.minimum(y0 + 1, gh - 1), np.minimum(x0 + 1, gw - 1)
    ty, tx = (fy - y0)[:, None], (fx - x0)[None, :]
    a = g[np.ix_(y0, x0)] * (1 - tx) + g[np.ix_(y0, x1)] * tx
    b = g[np.ix_(y1, x0)] * (1 - tx) + g[np.ix_(y1, x1)] * tx
    return a * (1 - ty) + b * ty


def pop_weight(lum, base):
    r = np.log2(np.maximum(lum, 1e-4)) - base
    return m.smoothstep(R0, R1, r) * m.smoothstep(Y0, Y1, lum)


def present(rgb, kind, display=H):
    """On-screen relative BT.2020 for v10 engine output under candidate `kind`."""
    peak = m.presentation_peak()
    if kind == 'v10':
        return m.present(rgb, peak, display)
    if kind == 'shoulder3':
        top = min(SHOULDER_TOP, peak)
        lum = np.maximum(rgb @ m.L2020, 0)
        mapped = m.map_edr_luminance(np.minimum(lum, top), top, display)
        return m.present(rgb, top, display, mapped_lum=mapped)
    lum = np.maximum(rgb @ m.L2020, 0)
    base = local_base(lum)
    y = lum
    if 'pop' in kind:
        y = y * 2.0 ** (POP_STOPS * pop_weight(lum, base))
    mapped = m.map_edr_luminance(y, peak, display)
    if 'detail' in kind:
        bl = 2.0 ** base
        detail = np.maximum(y, 1e-6) / bl
        kept = m.map_edr_luminance(bl, peak, display) * detail
        wgt = m.smoothstep(DETAIL_FROM[0], DETAIL_FROM[1], bl)
        mapped = np.minimum(mapped + (kept - mapped) * wgt, display)
    return m.present(rgb, peak, display, mapped_lum=np.minimum(mapped, display))


def stats(scr, ref, sdr, codes):
    y, yr, ys = (np.maximum(a @ m.L2020, 1e-6) for a in (scr, ref, sdr))
    p50, p995 = np.percentile(y, [50, 99.5])
    r50, r995 = np.percentile(yr, [50, 99.5])
    s50, s995 = np.percentile(ys, [50, 99.5])
    mid = yr < 0.5
    moved = np.abs(np.log2(y / yr)) > 0.05
    luma = np.clip(codes, 0, 1) @ m.L709
    bright = (luma[:-1, :-1] > 0.70) & (luma[:-1, :-1] < 0.985)
    g, gs = S.grad_log(y), S.grad_log(ys)
    tex = float(g[bright].mean() / max(gs[bright].mean(), 1e-9)) if bright.sum() > 500 else None
    top = y >= np.percentile(y, 99)
    return dict(mid_vs_v10_stops=float(np.log2(p50 / r50)),
                midtone_pixels_moved=float((moved & mid).sum() / max(mid.sum(), 1)),
                pixels_moved=float(moved.mean()),
                spread_stops=float(np.log2(p995 / p50)), v10_spread_stops=float(np.log2(r995 / r50)),
                sdr_spread_stops=float(np.log2(s995 / s50)),
                top1_vs_v10_stops=float(np.log2(y[top].mean() / yr[top].mean())),
                bright_texture_vs_sdr=tex, at_ceiling=float((y >= 0.99 * H).mean()))


def card(display=H):
    c = L.test_card()
    h, w = c.shape[:2]
    rows = h // 4
    yy, xx = np.mgrid[0:h, 0:w]
    wall = (yy > 2 * rows + 10) & (yy < 3 * rows - 10) & (xx > 20) & (xx < w // 3 - 20)
    out = m.engine(c)
    res = {}
    for k in CANDIDATES:
        y = present(out, k, display) @ m.L2020
        lights = []
        for cx, rad in [(0.45, 3), (0.55, 6), (0.65, 10), (0.78, 16), (0.90, 24)]:
            d = np.hypot(xx - cx * w, yy - 2.5 * rows)
            lights.append(float(np.log2(y[d < max(1, rad * 0.5)].mean() / y[wall].mean())))
        res[k] = dict(light_over_wall_stops=lights)
    return res


def temporal(seq, display=H):
    """Mean |frame-to-frame change| in stops on screen, candidate over v10 (1 = as steady as v10)."""
    res = {}
    outs = [m.engine(f, state=m.proxy_state(f @ m.L709)) for f in seq]
    for k in CANDIDATES:
        ys = [np.log2(np.maximum(present(o, k, display) @ m.L2020, 1e-4)) for o in outs]
        res[k] = float(np.mean([np.abs(b - a).mean() for a, b in zip(ys, ys[1:])]))
    base = res['v10']
    return {k: v / base for k, v in res.items()}


CROPS = [('snow', (1408, 800, 1024, 576), 30.0), ('title-sky', (2592, 1440, 1024, 576), 26.0),
         ('dark-sky', (1408, 416, 1024, 576), 24.0)]


def tile(scr, text, size=(480, 270)):
    img = Image.fromarray(S.to_srgb8(scr, H)).resize(size, Image.BILINEAR)
    return S.label(img, text)


def main(argv):
    root = os.path.abspath(argv[0]) if argv and not argv[0].startswith('--') else os.path.abspath(
        os.path.join(HERE, '..', '..'))
    quick = '--quick' in argv
    out_dir = os.path.join(root, 'results', 'hdr-look')
    os.makedirs(out_dir, exist_ok=True)
    src = L.caminandes(root)
    t0 = time.time()
    stills = L.decode(src, 'fps=1/4,' + L.scale_filter(960, 540), 15, 960, 540)
    if quick:
        stills = stills[::4]
    result = dict(version='hdr-look-highlights-v1', headroom=H, base_rows=BASE_ROWS, pop_stops=POP_STOPS,
                  pop_ratio=[R0, R1], pop_level=[Y0, Y1], shoulder_top=SHOULDER_TOP, stills={}, crops={})
    per = {k: [] for k in CANDIDATES}
    tiles = []
    for i, f in enumerate(stills):
        out = m.engine(f)
        ref = present(out, 'v10')
        sdr = m.sdr_reference(f)
        row = [tile(sdr, 'SDR')]
        for k in CANDIDATES:
            scr = ref if k == 'v10' else present(out, k)
            per[k].append(stats(scr, ref, sdr, f))
            row.append(tile(scr, k))
        if i in ((0, 2, 5, 9) if not quick else (0, 1, 2, 3)):
            tiles += row
    result['stills'] = {k: S.pool(v) for k, v in per.items()}
    print(f'stills done ({time.time() - t0:.0f} s)', flush=True)
    crop_tiles = []
    for name, (x, y, w, h), at in CROPS:
        codes = L.decode(src, L.scale_filter(w, h, (x, y, w, h)), 1, w, h, start=at)[0].astype(np.float64)
        whole = L.decode(src, L.scale_filter(960, 540), 1, 960, 540, start=at)[0].astype(np.float64)
        out = m.engine(codes, state=m.proxy_state(whole @ m.L709))
        ref = present(out, 'v10')
        sdr = m.sdr_reference(codes)
        crop_tiles.append(tile(sdr, f'{name}: SDR'))
        result['crops'][name] = {}
        for k in CANDIDATES:
            scr = ref if k == 'v10' else present(out, k)
            result['crops'][name][k] = stats(scr, ref, sdr, codes)
            crop_tiles.append(tile(scr, f'{name}: {k}'))
    print(f'crops done ({time.time() - t0:.0f} s)', flush=True)
    result['card'] = card()
    seq = L.decode(src, L.scale_filter(480, 270), 25 if quick else 60, 480, 270, start=10.4)
    result['temporal_vs_v10'] = temporal([s.astype(np.float64) for s in seq])
    cols = 1 + len(CANDIDATES)
    S.sheet(tiles, cols, os.path.join(out_dir, 'highlights_preview_H2.png'))
    S.sheet(crop_tiles, cols, os.path.join(out_dir, 'highlights_crops_H2.png'))
    with open(os.path.join(out_dir, 'highlights.json'), 'w') as fh:
        json.dump(result, fh, indent=1)
    keys = ('mid_vs_v10_stops', 'midtone_pixels_moved', 'spread_stops', 'top1_vs_v10_stops', 'bright_texture_vs_sdr',
            'at_ceiling')
    print('stills (H 2):', '  '.join(keys))
    for k in CANDIDATES:
        s = result['stills'][k]
        print(f'  {k:11s}', '  '.join(f'{s[q]:.3f}' if s[q] is not None else '-' for q in keys))
    print(f"  SDR spread {result['stills']['v10']['sdr_spread_stops']:.3f}")
    for name in result['crops']:
        print(name, '  '.join(f"{k} spread {v['spread_stops']:.2f} top1 {v['top1_vs_v10_stops']:+.2f} "
                              f"mid {v['midtone_pixels_moved']:.3f}" for k, v in result['crops'][name].items()),
              f"(SDR {result['crops'][name]['v10']['sdr_spread_stops']:.2f})")
    print('card lights over wall:', {k: [round(v, 2) for v in d['light_over_wall_stops']] for k, d in result['card'].items()})
    print('temporal change vs v10:', {k: round(v, 3) for k, v in result['temporal_vs_v10'].items()})
    print(f'done ({time.time() - t0:.0f} s)')


if __name__ == '__main__':
    main(sys.argv[1:])
