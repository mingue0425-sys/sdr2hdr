"""HDR-look study: where calibrated-v10-youtube's output lands on a small-headroom screen, and what the look candidates
(looks.py) change. Writes results/hdr-look/study.json and PNG figures that read on an SDR screen.

Material (source only; nothing is fitted to it):
- 15 stills of the Caminandes SDR stream in the repo (every 4 s, 960x540, area-downscaled from UHD);
- a synthetic test card (looks.test_card): grey ramp, colour and skin patches, a broad white wall next to small
  lights, a soft sky with a dark ridge;
- 100 consecutive frames (2 s at 50 fps, 480x270) for frame-to-frame change;
- two native-resolution UHD crops (1024x576): a dark-to-blue sky gradient and a sky with clouds, for banding.
The Caminandes pair is a frozen/virgin candidate: it is used here as a picture only, no value is tuned on it, and
its HLG rendition is never opened.

Units: on-screen relative luminance Y (BT.2020), 1 = SDR white (the brightness of the desktop's white), up to the
display's current EDR headroom H. "SDR" is the same codes shown by a plain SDR player: BT.1886 (gamma 2.4), white 1.

Usage: python3 -I tools/hdr-look/study.py [REPO_ROOT] [--quick]
"""
import json
import os
import sys
import time

import numpy as np
from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import looks as L  # noqa: E402
import v10_model as m  # noqa: E402



def _load_artifact_metrics():
    """The banding score lives on branch upgrade-metrics (tools/artifact-metrics, which imports
    tools/deblock-reference/flicker_mc.py). Use a checkout that has it, else read both files out of git into a cache."""
    root = os.path.abspath(os.path.join(HERE, '..', '..'))
    if os.path.exists(os.path.join(root, 'tools', 'artifact-metrics', 'artifact_metrics.py')):
        sys.path.insert(0, os.path.join(root, 'tools', 'artifact-metrics'))
    else:
        import subprocess
        cache = os.path.join(root, 'results', 'hdr-look', '.metrics-cache')
        for rel, sub in (('tools/artifact-metrics/artifact_metrics.py', 'artifact-metrics'),
                         ('tools/deblock-reference/flicker_mc.py', 'deblock-reference')):
            os.makedirs(os.path.join(cache, sub), exist_ok=True)
            for ref in ('upgrade-metrics', 'origin/upgrade-metrics'):
                r = subprocess.run(['git', '-C', root, 'show', f'{ref}:{rel}'], capture_output=True)
                if r.returncode == 0:
                    open(os.path.join(cache, sub, os.path.basename(rel)), 'wb').write(r.stdout)
                    break
            else:
                raise SystemExit(f'need {rel} from branch upgrade-metrics (git fetch origin upgrade-metrics)')
        sys.path.insert(0, os.path.join(cache, 'artifact-metrics'))
    import artifact_metrics
    return artifact_metrics


HEADROOMS = (1.5, 2.0, 3.0, 5.0)
MAIN_H = 2.0
# (engine, presentation) rows; presentation names beyond looks.PRESENTATIONS are handled here
ROWS = [('v10', 'as-is'), ('v10', 'fit50'), ('v10', 'fit'), ('v10', 'fit-full'), ('v10', 'fit-detail'),
        ('v10', 'fit-scene'), ('punch', 'as-is'), ('punch-hold', 'as-is'), ('punch-hold', 'fit'),
        ('punch-hold', 'fit-detail')]
LABELS = {('v10', 'as-is'): 'v10 (today)', ('v10', 'fit50'): 'fit 0.5', ('v10', 'fit'): 'fit 0.75',
          ('v10', 'fit-full'): 'fit full', ('v10', 'fit-detail'): 'fit 0.75 + detail',
          ('v10', 'fit-scene'): 'fit per scene', ('punch', 'as-is'): 'punch', ('punch-hold', 'as-is'): 'punch+hold',
          ('punch-hold', 'fit'): 'punch+hold, fit 0.75', ('punch-hold', 'fit-detail'): 'punch+hold, fit+detail'}


def key(e, p):
    return f'{e}|{p}'


def present(rgb, kind, display, scene_k=None):
    peak = m.presentation_peak()
    if kind == 'fit50':
        k = L.fit_scale(display, peak, 0.5)
        return m.present(rgb * k, peak * k, display)
    if kind == 'fit-scene':
        k = 1.0 if scene_k is None else scene_k
        return m.present(rgb * k, peak * k, display)
    return L.present(rgb, kind, display)


def scene_scale(engine_lum, display, exponent=L.FIT_EXPONENT):
    """Per-scene headroom fit: scale only as far as this frame's own bright end (99.5th percentile of the engine's
    output, at least 1) requires: k = min(1, (H / q)^exponent)."""
    if not np.isfinite(display):
        return 1.0
    q = max(float(np.percentile(engine_lum, 99.5)), 1.0)
    return float(min(1.0, (max(display, 1.0) / q) ** exponent)) if q > display else 1.0


def grad_log(y):
    lg = np.log2(np.maximum(y, 1e-4))
    gx = np.abs(np.diff(lg, axis=1))[:-1]
    gy = np.abs(np.diff(lg, axis=0))[:, :-1]
    return gx + gy


def chroma(rgb):
    """Colourfulness relative to brightness (ICtCp chroma / I, so a dimmer copy of the same colour scores the
    same) and hue angle in degrees."""
    itp = m.ictcp(np.maximum(rgb, 0) * m.WHITE)
    c = np.hypot(itp[..., 1], itp[..., 2]) / np.maximum(itp[..., 0], 1e-3)
    return c, np.degrees(np.arctan2(itp[..., 2], itp[..., 1]))


def frame_stats(screen, sdr_rgb, codes, display, unl_rgb):
    y = np.maximum(screen @ m.L2020, 0)
    ys = np.maximum(sdr_rgb @ m.L2020, 0)
    luma = np.clip(codes, 0, 1) @ m.L709
    p50, p995, p999 = np.percentile(y, [50, 99.5, 99.9])
    s50, s995 = np.percentile(ys, [50, 99.5])
    bright = (luma[:-1, :-1] > 0.70) & (luma[:-1, :-1] < 0.985)
    g, gs = grad_log(y), grad_log(ys)
    tex = float(g[bright].mean() / max(gs[bright].mean(), 1e-9)) if bright.sum() > 500 else None
    c, _ = chroma(screen)
    cu, _ = chroma(unl_rgb)
    hb = luma > 0.6
    sat = float(c[hb].mean() / max(cu[hb].mean(), 1e-9)) if hb.sum() > 500 else None
    return dict(mean=float(y.mean()), p50=float(p50), p995=float(p995), p999=float(p999),
                above_white=float((y > 1.0).mean()), at_ceiling=float((y >= 0.99 * display).mean()),
                pop_stops=float(np.log2(max(p995, 1e-6) / max(p50, 1e-6))),
                sdr_pop_stops=float(np.log2(max(s995, 1e-6) / max(s50, 1e-6))),
                mid_vs_sdr_stops=float(np.log2(max(p50, 1e-6) / max(s50, 1e-6))),
                mean_vs_sdr_stops=float(np.log2(y.mean() / max(ys.mean(), 1e-6))),
                bright_texture_vs_sdr=tex, bright_saturation_vs_unlimited=sat)


def pool(rows):
    out = {}
    for k in rows[0]:
        vals = [r[k] for r in rows if r[k] is not None]
        out[k] = float(np.mean(vals)) if vals else None
    return out


# --- test card measures ---------------------------------------------------------------------------------------------

def card_measures(card, display):
    h, w = card.shape[:2]
    rows = h // 4
    yy, xx = np.mgrid[0:h, 0:w]
    lights = [(0.45, 3), (0.55, 6), (0.65, 10), (0.78, 16), (0.90, 24)]
    wall = (yy > 2 * rows + 10) & (yy < 3 * rows - 10) & (xx > 20) & (xx < w // 3 - 20)
    patches = 12
    pw = w // patches
    res = {}
    unl = m.engine(card)
    unl_c, unl_h = chroma(unl)
    for e, p in ROWS:
        out = m.engine(card, **L.ENGINES[e])
        k = scene_scale(out @ m.L2020, display)
        scr = present(out, p, display, k)
        y = scr @ m.L2020
        wall_y = float(y[wall].mean())
        light_y = []
        for cx, rad in lights:
            d = np.hypot(xx - cx * w, yy - 2.5 * rows)
            light_y.append(float(y[d < max(1, rad * 0.5)].mean()))
        c, hue = chroma(scr)
        skin = []
        for i in (0, 1, 10, 11):
            sl = (slice(rows + 10, 2 * rows - 10), slice(i * pw + 8, (i + 1) * pw - 8))
            ysdr = float((m.sdr_reference(card[sl]) @ m.L2020).mean())
            dh = float(np.mean((hue[sl] - unl_h[sl] + 180) % 360 - 180))
            skin.append(dict(patch=i, vs_sdr_stops=float(np.log2(y[sl].mean() / ysdr)), hue_shift_deg=dh,
                             saturation_vs_unlimited=float(c[sl].mean() / max(unl_c[sl].mean(), 1e-9))))
        # halo: overshoot of the sky next to the dark ridge relative to the sky 30-60 px away (same rows)
        sky = slice(3 * rows, h)
        ys = y[sky]
        ridge = card[sky][..., 0] < 0.3
        near = np.zeros_like(ridge)
        far = np.zeros_like(ridge)
        for dy in range(1, 9):
            near |= np.roll(ridge, -dy, 0) & ~ridge
        for dy in range(30, 60):
            far |= np.roll(ridge, -dy, 0) & ~ridge
        near &= ~far
        # compare against the same pixels in the plain presentation (no detail step) at this headroom
        plain = present(out, 'fit' if p == 'fit-detail' else p, display, k) @ m.L2020
        halo = float(np.mean(ys[near] / np.maximum(plain[sky][near], 1e-6)) - 1)
        res[key(e, p)] = dict(wall=wall_y, lights=light_y,
                              light_over_wall_stops=[float(np.log2(v / wall_y)) for v in light_y],
                              skin=skin, halo_near_edge=halo, scene_k=k)
    return res


# --- flicker --------------------------------------------------------------------------------------------------------

def cell_means(y, gy=9, gx=16):
    h, w = y.shape
    y = y[: h - h % gy, : w - w % gx]
    return y.reshape(gy, y.shape[0] // gy, gx, y.shape[1] // gx).mean((1, 3))


def flicker(seq, display, fps=50.0):
    """Mean |frame-to-frame change| of log2 cell means (16x9), each row over the same change of the SDR picture."""
    tau = 0.5
    alpha = 1 - np.exp(-1 / (fps * tau))
    sdr_cells = [np.log2(cell_means(m.sdr_reference(f) @ m.L2020) + 1e-4) for f in seq]
    base = np.mean([np.abs(b - a).mean() for a, b in zip(sdr_cells, sdr_cells[1:])])
    res = {}
    for e, p in ROWS:
        cells, ks = [], []
        logk = None
        prev_mean = None
        for f in seq:
            out = m.engine(f, **L.ENGINES[e])
            lum = out @ m.L2020
            target = np.log2(scene_scale(lum, display))
            mean_now = np.log2(max(float(lum.mean()), 1e-4))
            cut = prev_mean is not None and abs(mean_now - prev_mean) > 1.25
            logk = target if (logk is None or cut) else logk + alpha * (target - logk)
            prev_mean = mean_now
            ks.append(2 ** logk)
            scr = present(out, p, display, 2 ** logk)
            cells.append(np.log2(cell_means(scr @ m.L2020) + 1e-4))
        change = np.mean([np.abs(b - a).mean() for a, b in zip(cells, cells[1:])])
        res[key(e, p)] = dict(change_vs_sdr=float(change / base), scene_k_range=[float(min(ks)), float(max(ks))])
    return dict(sdr_change_stops=float(base), rows=res)


# --- banding --------------------------------------------------------------------------------------------------------

def pq10(y):
    return np.round(m.pq_encode(np.maximum(y, 0) * m.WHITE / 10000.0) * 1023).astype(np.int32)


def banding(crops, display):
    am = _load_artifact_metrics()
    res = {}
    for name, img in crops.items():
        row = {'sdr (source luma, 10-bit steps)': float(am.banding_score(np.round(np.clip(img @ m.L709, 0, 1) * 1023).astype(np.int32))[0])}
        for e, p in ROWS:
            if p in ('fit50', 'fit-scene') or (e == 'punch'):
                continue
            out = m.engine(img, **L.ENGINES[e])
            k = scene_scale(out @ m.L2020, display)
            row[key(e, p)] = float(am.banding_score(pq10(present(out, p, display, k) @ m.L2020))[0])
        res[name] = row
    return res


# --- pictures -------------------------------------------------------------------------------------------------------

M2020_709 = np.linalg.inv(m.M709_2020)


def to_srgb8(screen, display):
    """On-screen BT.2020 relative to SDR white -> 8-bit sRGB of an image whose white is the display's peak (H): the
    whole picture is scaled by 1/H so the SDR screen shows the same ratios the EDR screen would."""
    rgb = np.clip((screen / display) @ M2020_709.T, 0, 1)
    enc = np.where(rgb <= 0.0031308, 12.92 * rgb, 1.055 * rgb ** (1 / 2.4) - 0.055)
    return (np.clip(enc, 0, 1) * 255 + 0.5).astype(np.uint8)


BANDS = [(-99, -4, (20, 20, 60)), (-4, -3, (40, 40, 140)), (-3, -2, (30, 90, 200)), (-2, -1, (40, 160, 160)),
         (-1, -0.5, (60, 170, 70)), (-0.5, 0, (150, 200, 60)), (0, 0.5, (240, 220, 40)), (0.5, 1.0, (250, 140, 30)),
         (1.0, 1.5, (230, 40, 40)), (1.5, 99, (250, 120, 250))]


def false_colour(y):
    s = np.log2(np.maximum(y, 1e-6))
    out = np.zeros(y.shape + (3,), np.uint8)
    for lo, hi, col in BANDS:
        out[(s >= lo) & (s < hi)] = col
    return out


def label(img, text):
    d = ImageDraw.Draw(img)
    d.rectangle([0, 0, 8 * len(text) + 8, 14], fill=(0, 0, 0))
    d.text((4, 1), text, fill=(255, 255, 255))
    return img


def sheet(tiles, cols, path):
    w, h = tiles[0].size
    rows = (len(tiles) + cols - 1) // cols
    s = Image.new('RGB', (w * cols, h * rows), (0, 0, 0))
    for i, t in enumerate(tiles):
        s.paste(t, ((i % cols) * w, (i // cols) * h))
    s.save(path, optimize=True)


def previews(stills, picks, display, out_dir, tag):
    cols = [('sdr', None)] + [r for r in ROWS if r in (('v10', 'as-is'), ('v10', 'fit50'), ('v10', 'fit'),
                                                        ('v10', 'fit-detail'), ('punch-hold', 'fit'))]
    tiles, ftiles = [], []
    for idx in picks:
        f = stills[idx]
        small = f
        for e, p in cols:
            if e == 'sdr':
                scr = m.sdr_reference(small)
                name = 'SDR player'
            else:
                out = m.engine(small, **L.ENGINES[e])
                scr = present(out, p, display, scene_scale(out @ m.L2020, display))
                name = LABELS[(e, p)]
            im = Image.fromarray(to_srgb8(scr, display)).resize((384, 216), Image.LANCZOS)
            tiles.append(label(im, name))
            fc = Image.fromarray(false_colour(scr @ m.L2020)).resize((384, 216), Image.NEAREST)
            ftiles.append(label(fc, name))
    sheet(tiles, len(cols), os.path.join(out_dir, f'preview_{tag}.png'))
    sheet(ftiles, len(cols), os.path.join(out_dir, f'falsecolour_{tag}.png'))


def legend(path):
    im = Image.new('RGB', (700, 40), (255, 255, 255))
    d = ImageDraw.Draw(im)
    x = 4
    for lo, hi, col in BANDS:
        d.rectangle([x, 4, x + 60, 20], fill=col)
        t = f'<{hi:g}' if lo < -50 else (f'>{lo:g}' if hi > 50 else f'{lo:g}..{hi:g}')
        d.text((x, 24), t, fill=(0, 0, 0))
        x += 69
    im.save(path)


def plot(series, path, title, xlab, ylab, xr, yr, logy=False, size=(760, 440)):
    """Tiny line plot with PIL: series = [(name, xs, ys, (r,g,b))]."""
    W, H = size
    ml, mr, mt, mb = 60, 170, 28, 40
    im = Image.new('RGB', size, (255, 255, 255))
    d = ImageDraw.Draw(im)

    def tx(v):
        return ml + (v - xr[0]) / (xr[1] - xr[0]) * (W - ml - mr)

    def ty(v):
        v = np.log2(np.maximum(v, 1e-6)) if logy else v
        lo, hi = (np.log2(yr[0]), np.log2(yr[1])) if logy else yr
        return H - mb - (np.clip(v, lo, hi) - lo) / (hi - lo) * (H - mt - mb)
    d.rectangle([ml, mt, W - mr, H - mb], outline=(0, 0, 0))
    for gv in (np.arange(np.ceil(np.log2(yr[0])), np.log2(yr[1]) + 1e-9) if logy else np.linspace(yr[0], yr[1], 5)):
        v = 2 ** gv if logy else gv
        y = ty(v)
        d.line([ml, y, W - mr, y], fill=(225, 225, 225))
        d.text((4, y - 6), f'{v:.3g}', fill=(0, 0, 0))
    for gv in np.linspace(xr[0], xr[1], 6):
        d.text((tx(gv) - 10, H - mb + 4), f'{gv:.3g}', fill=(0, 0, 0))
    d.text((ml, 6), title, fill=(0, 0, 0))
    d.text((W // 2 - 40, H - 16), xlab, fill=(0, 0, 0))
    d.text((W - mr + 6, mt - 18), ylab, fill=(0, 0, 0))
    for i, (name, xs, ys, col) in enumerate(series):
        pts = [(tx(a), ty(b)) for a, b in zip(xs, ys)]
        d.line(pts, fill=col, width=2)
        d.line([W - mr + 8, mt + 10 + 16 * i, W - mr + 28, mt + 10 + 16 * i], fill=col, width=3)
        d.text((W - mr + 32, mt + 4 + 16 * i), name, fill=(0, 0, 0))
    im.save(path)


COLOURS = [(0, 0, 0), (220, 40, 40), (240, 140, 20), (30, 120, 220), (20, 160, 80), (150, 60, 200), (120, 120, 120),
           (0, 170, 170), (200, 0, 120), (100, 70, 20)]


def curves(out_dir):
    codes = np.linspace(0.02, 1, 200)
    grey = np.stack([codes] * 3, -1)
    sdr = m.sdr_reference(grey) @ m.L2020
    out = m.engine(grey)
    series = [('SDR player', codes, sdr, COLOURS[0]), ('v10, no limit', codes, out @ m.L2020, COLOURS[6])]
    data = {'codes': codes.tolist(), 'sdr': sdr.tolist(), 'v10_unlimited': (out @ m.L2020).tolist()}
    for i, hh in enumerate((1.5, 2.0, 3.0)):
        y = present(out, 'as-is', hh) @ m.L2020
        series.append((f'v10 today, H {hh:g}', codes, y, COLOURS[1 + i]))
        data[f'as-is_H{hh:g}'] = y.tolist()
    for i, kind in enumerate(('fit50', 'fit', 'fit-full')):
        y = present(out, kind, MAIN_H) @ m.L2020
        series.append((f'{kind}, H 2', codes, y, COLOURS[4 + i if i < 2 else 7]))
        data[f'{kind}_H2'] = y.tolist()
    plot(series, os.path.join(out_dir, 'curves.png'), 'Grey ramp: SDR code -> on-screen luminance (1 = SDR white)',
         'SDR code', 'Y (log2)', (0, 1), (0.004, 8), logy=True)
    return data


def histograms(stills, out_dir, display):
    edges = np.linspace(-7, 3, 81)
    centres = (edges[1:] + edges[:-1]) / 2
    series, data = [], {}
    rows = [('sdr', None), ('v10', 'as-is'), ('v10', 'fit50'), ('v10', 'fit'), ('v10', 'fit-full'),
            ('punch-hold', 'fit')]
    for i, (e, p) in enumerate(rows):
        hist = np.zeros(len(centres))
        for f in stills:
            if e == 'sdr':
                y = m.sdr_reference(f) @ m.L2020
            else:
                out = m.engine(f, **L.ENGINES[e])
                y = present(out, p, display, scene_scale(out @ m.L2020, display)) @ m.L2020
            hist += np.histogram(np.log2(np.maximum(y, 2 ** -7)), edges)[0]
        hist /= hist.sum()
        name = 'SDR player' if e == 'sdr' else LABELS[(e, p)]
        series.append((name, centres, hist, COLOURS[i]))
        data[name] = hist.tolist()
    plot(series, os.path.join(out_dir, f'histogram_H{display:g}.png'),
         f'On-screen luminance, 15 Caminandes stills, H = {display:g} (x: log2 Y, 0 = SDR white)', 'log2 Y',
         'share', (-7, 3), (0, max(max(s[2]) for s in series) * 1.05))
    return dict(edges=edges.tolist(), rows=data)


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
    card = L.test_card()
    print(f'stills {len(stills)} ({time.time() - t0:.0f} s)', flush=True)

    result = dict(version='hdr-look-v1', model='tools/hdr-look/v10_model.py (calibrated-v10-youtube port)',
                  presentation_peak=m.presentation_peak(), sdr_white_engine=float(m.engine(np.ones(3)) @ m.L2020),
                  fit_exponent=L.FIT_EXPONENT, rows={key(e, p): LABELS[(e, p)] for e, p in ROWS}, headrooms={})
    engines = {e: [m.engine(f, **L.ENGINES[e]) for f in stills] for e in L.ENGINES}
    unl = engines['v10']
    for hh in HEADROOMS:
        per = {}
        for e, p in ROWS:
            rows = []
            for f, out, u in zip(stills, engines[e], unl):
                k = scene_scale(out @ m.L2020, hh)
                rows.append(frame_stats(present(out, p, hh, k), m.sdr_reference(f), f, hh, u))
            per[key(e, p)] = pool(rows)
        # unlimited reference
        per['v10|unlimited'] = pool([frame_stats(u, m.sdr_reference(f), f, 1e9, u) for f, u in zip(stills, unl)])
        result['headrooms'][f'{hh:g}'] = dict(stills=per, card=card_measures(card, hh))
        print(f'H {hh:g} done ({time.time() - t0:.0f} s)', flush=True)

    # two 2 s stretches: a hard cut (dark to bright snow at about 11.2 s) and a fade up from black (22.8-23.8 s)
    result['flicker_H2'] = {}
    for name, start in (('cut at 11.2 s', 10.4), ('fade from black, 22.8-23.8 s', 22.0)):
        seq = L.decode(src, L.scale_filter(480, 270), 40 if quick else 100, 480, 270, start=start)
        result['flicker_H2'][name] = flicker(seq, MAIN_H)
    print(f'flicker done ({time.time() - t0:.0f} s)', flush=True)

    crops = {'dark-to-blue sky (t=24 s)': L.decode(src, L.scale_filter(1024, 576, (1400, 420, 1024, 576)), 1, 1024,
                                                   576, start=24.0)[0],
             'sky with clouds (t=26 s)': L.decode(src, L.scale_filter(1024, 576, (2600, 1450, 1024, 576)), 1, 1024,
                                                  576, start=26.0)[0]}
    result['banding_H2'] = banding(crops, MAIN_H)
    print(f'banding done ({time.time() - t0:.0f} s)', flush=True)

    result['curves'] = curves(out_dir)
    result['histogram_H2'] = histograms(stills, out_dir, MAIN_H)
    legend(os.path.join(out_dir, 'falsecolour_legend.png'))
    picks = [i for i in (3, 6, 10, 5) if i < len(stills)]
    for hh, tag in ((2.0, 'H2'), (1.5, 'H1.5'), (3.0, 'H3')):
        previews(stills, picks, hh, out_dir, tag)
    card_tiles = []
    for e, p in [('sdr', None), ('v10', 'as-is'), ('v10', 'fit'), ('v10', 'fit-detail'), ('punch-hold', 'fit')]:
        if e == 'sdr':
            scr = m.sdr_reference(card)
        else:
            out = m.engine(card, **L.ENGINES[e])
            scr = present(out, p, MAIN_H, scene_scale(out @ m.L2020, MAIN_H))
        card_tiles.append(label(Image.fromarray(to_srgb8(scr, MAIN_H)).resize((480, 270), Image.LANCZOS),
                                'SDR player' if e == 'sdr' else LABELS[(e, p)]))
    sheet(card_tiles, 5, os.path.join(out_dir, 'card_H2.png'))
    with open(os.path.join(out_dir, 'study.json'), 'w') as fh:
        json.dump(result, fh, indent=1)
    print(f'wrote {out_dir} ({time.time() - t0:.0f} s)')


if __name__ == '__main__':
    main(sys.argv[1:])
