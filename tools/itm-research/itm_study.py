"""Measure the presentation candidates (candidates.py) against v10 at the Mac's headroom (H = 2).

Material (no tuning on any of it; the candidate constants are set from first principles in candidates.py):
- five synthetic scenes with bright saturated light (scenes.py): sunset, neon, fire, flowers, night street;
  as clean 8-bit codes and through libx264 CRF 34 (blocky, like a low-bitrate stream), 25 frames each;
- the repository's Caminandes SDR (15 stills, 4 s apart, plus its dark-sky crop) for midtones, shadows and artefacts;
- a colour sweep (9 hues x 4 code levels) for hue and saturation at the top.

Measures (all on the on-screen picture, relative BT.2020, 1 = SDR white):
- mid_vs_v10: log2 of the median against v10 (stops); midtone_moved: share of pixels below 0.8 that changed by more
  than 0.05 stop; moved: share of all pixels that changed by more than 0.05 stop.
- overflow: share of pixels where v10's presentation desaturates (a channel would pass H).
- in the overflow pixels: hue error against the same engine output on an unlimited screen (degrees, ICtCp), the
  saturation kept (ICtCp chroma / I against unlimited, as hdr-look/study.chroma), and the luminance against v10.
- shadow contrast: log2(p50 / p05) of the picture; the same for a BT.1886 SDR player and a gamma-1.961 player (what
  macOS players do with untagged-gamma BT.709 video).
- banding: CAMBI-style score (artifact_metrics.banding_score, branch upgrade-metrics) of 10-bit PQ of the picture.
- dark block step: mean |step| across the 8 px codec grid in 10-bit PQ codes, inside flat dark source areas of the
  compressed scenes and Caminandes' dark crop (how visible the block edges are), and the grid ratio.
- temporal: mean |frame-to-frame change| of log luminance (16 x 9 cells and per pixel), candidate over v10.
- flat_at_ceiling: share of the picture inside connected flat areas (>= 64 px) at 99% of H (white patches).

Command line:  python3 -I tools/itm-research/itm_study.py [REPO] [--quick]
Writes results/itm-research/study.json and preview PNGs; prints the main table. About 6-10 minutes.
"""
import json
import os
import sys
import time

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, '..', 'hdr-look'))
import candidates as C  # noqa: E402
import looks as L  # noqa: E402
import scenes as SC  # noqa: E402
import study as HS  # noqa: E402  (hdr-look/study.py: helpers and the banding score loader)
import v10_model as m  # noqa: E402

H = 2.0
NAMES = C.CANDIDATES + ('shot',)


def screen(out, kind, display=H, shot_peak=None):
    if kind == 'shot':
        peak = max(float(shot_peak if shot_peak is not None else (out @ m.L2020).max()), 1.0001)
        return m.present(out, min(peak, m.presentation_peak()), display)
    return C.present(out, kind, display)


def flat_at_ceiling(y, display=H, min_area=64):
    """Share of pixels in 4-connected groups of at least min_area pixels that sit at >= 99% of the ceiling."""
    mask = y >= 0.99 * display
    if not mask.any():
        return 0.0
    h, w = mask.shape
    lab = -np.ones((h, w), np.int64)
    total = 0
    ys, xs = np.nonzero(mask)
    for sy, sx in zip(ys, xs):
        if lab[sy, sx] >= 0:
            continue
        stack = [(sy, sx)]
        lab[sy, sx] = 1
        n = 0
        while stack:
            cy, cx = stack.pop()
            n += 1
            for ny, nx in ((cy + 1, cx), (cy - 1, cx), (cy, cx + 1), (cy, cx - 1)):
                if 0 <= ny < h and 0 <= nx < w and mask[ny, nx] and lab[ny, nx] < 0:
                    lab[ny, nx] = 1
                    stack.append((ny, nx))
        if n >= min_area:
            total += n
    return total / (h * w)


def colour_stats(scr, ref_scr, unl, mask):
    if mask.sum() < 50:
        return dict(hue_err_deg=None, sat_kept=None, lum_vs_v10_stops=None)
    c, hue = HS.chroma(scr)
    cu, hu = HS.chroma(unl)
    dh = np.abs((hue - hu + 180) % 360 - 180)
    y = np.maximum(scr @ m.L2020, 1e-6)
    yr = np.maximum(ref_scr @ m.L2020, 1e-6)
    return dict(hue_err_deg=float(dh[mask].mean()), sat_kept=float(c[mask].mean() / max(cu[mask].mean(), 1e-9)),
                lum_vs_v10_stops=float(np.log2(y[mask] / yr[mask]).mean()))


def picture_stats(scr, ref_scr, out, display=H):
    y = np.maximum(scr @ m.L2020, 1e-7)
    yr = np.maximum(ref_scr @ m.L2020, 1e-7)
    moved = np.abs(np.log2(y / yr)) > 0.05
    mid = yr < 0.8
    p05, p50 = np.percentile(y, [5, 50])
    unl = m.present(out, m.presentation_peak(), 1e6)
    over = C.overflow_mask(out, display)
    d = dict(mid_vs_v10=float(np.log2(p50 / np.percentile(yr, 50))), midtone_moved=float((moved & mid).sum() / max(mid.sum(), 1)),
             moved=float(moved.mean()), overflow=float(over.mean()), shadow_contrast=float(np.log2(p50 / max(p05, 1e-7))),
             flat_at_ceiling=float(flat_at_ceiling(y, display)))
    d.update(colour_stats(scr, ref_scr, unl, over))
    return d


def sdr_shadow_contrast(codes):
    out = {}
    for name, gamma in (('bt1886', 2.4), ('mac_1961', 1.961)):
        y = (np.clip(codes, 0, 1) ** gamma) @ m.L709
        p05, p50 = np.percentile(np.maximum(y, 1e-7), [5, 50])
        out[name] = float(np.log2(p50 / max(p05, 1e-7)))
    return out


def dark_blocks(scr, codes, am, dark=0.25):
    """Block-edge visibility in flat dark source areas: mean |step| on the 8 px grid (10-bit PQ codes) and the ratio."""
    luma = np.clip(codes, 0, 1) @ m.L709
    h, w = luma.shape
    mask = np.zeros((h, w), bool)
    for by in range(0, h - 31, 32):
        for bx in range(0, w - 31, 32):
            blk = luma[by:by + 32, bx:bx + 32]
            if blk.max() < dark and blk.max() - blk.min() <= 3 / 255:
                mask[by:by + 32, bx:bx + 32] = True
    if mask.sum() < 2048:
        return None
    pq = HS.pq10(scr @ m.L2020).astype(np.float64)
    ratio, on, off = am.grid_ratio(pq, mask)
    return dict(grid_step_pq=on, grid_ratio=ratio, share=float(mask.mean()))


def cells(y):
    return np.log2(HS.cell_means(y) + 1e-4)


def temporal(frames, kinds, display=H):
    """Mean |frame-to-frame change| (cells and pixels) per candidate, over v10. The shot candidate follows the frame
    maximum with a 0.5 s release (instant attack), as a dynamic-metadata display mapping would."""
    outs = [m.engine(f, state=m.proxy_state(f @ m.L709)) for f in frames]
    res = {}
    for k in kinds:
        cs, ps = [], []
        held = None
        for o in outs:
            peak = float((o @ m.L2020).max())
            held = peak if held is None or peak > held else held + (peak - held) * (1 - np.exp(-1 / (25 * 0.5)))
            y = np.maximum(screen(o, k, display, held) @ m.L2020, 1e-4)
            cs.append(cells(y))
            ps.append(np.log2(y))
        res[k] = (float(np.mean([np.abs(b - a).mean() for a, b in zip(cs, cs[1:])])),
                  float(np.mean([np.abs(b - a).mean() for a, b in zip(ps, ps[1:])])))
    base = res['v10']
    return {k: dict(cells=v[0] / max(base[0], 1e-12), pixels=v[1] / max(base[1], 1e-12)) for k, v in res.items()}


def sweep():
    cols = {'red': (1, 0.15, 0.1), 'orange': (1, 0.55, 0.1), 'yellow': (1, 0.9, 0.15), 'green': (0.2, 0.9, 0.2),
            'cyan': (0.1, 0.85, 0.95), 'blue': (0.15, 0.3, 1.0), 'magenta': (0.95, 0.2, 0.9), 'skin': (0.98, 0.70, 0.60),
            'sky': (0.55, 0.75, 1.0)}
    res = {}
    for name, c in cols.items():
        for v in (0.8, 0.9, 0.95, 1.0):
            s = np.array(c, float)[None, :] * v
            out = m.engine(s, state=(1.0, 0.01, 0.1125))
            unl = m.present(out, m.presentation_peak(), 1e6)
            _, hu = HS.chroma(unl)
            cu, _ = HS.chroma(unl)
            row = {}
            for k in C.CANDIDATES:
                scr = C.present(out, k, H)
                cc, hh = HS.chroma(scr)
                row[k] = dict(hue_err=float(abs((hh[0] - hu[0] + 180) % 360 - 180)), sat=float(cc[0] / max(cu[0], 1e-9)),
                              lum=float((scr @ m.L2020)[0]))
            res[f'{name}@{v}'] = row
    return res


def tile(scr, text, size=(320, 180)):
    img = Image.fromarray(HS.to_srgb8(scr, H)).resize(size, Image.BILINEAR)
    return HS.label(img, text)


def main(argv):
    root = os.path.abspath(argv[0]) if argv and not argv[0].startswith('--') else os.path.abspath(os.path.join(HERE, '..', '..'))
    quick = '--quick' in argv
    out_dir = os.path.join(root, 'results', 'itm-research')
    os.makedirs(out_dir, exist_ok=True)
    am = HS._load_artifact_metrics()
    t0 = time.time()
    frames_n = 8 if quick else 25
    result = dict(version='itm-research-v1', headroom=H, alpha=C.ALPHA, deep_g=C.DEEP_G, deep_anchor=C.DEEP_ANCHOR,
                  deep_w=C.DEEP_W, deep_cap=C.DEEP_CAP, scenes={}, caminandes={}, sweep=sweep())
    view = ('v10', 'huesafe', 'huesafe1', 'deep', 'huesafe+deep', 'shot')
    tiles = []
    for name in SC.NAMES:
        seq = SC.sequence(name, frames_n)
        comp = SC.compressed(seq, crf=34)
        entry = {}
        for tag, frames in (('clean', seq), ('x264crf34', comp)):
            f = frames[0]
            out = m.engine(f, state=m.proxy_state(f @ m.L709))
            ref = C.present(out, 'v10', H)
            rows = {}
            for k in NAMES:
                scr = ref if k == 'v10' else screen(out, k)
                r = picture_stats(scr, ref, out)
                r['banding'] = float(am.banding_score(HS.pq10(scr @ m.L2020))[0])
                if tag != 'clean':
                    r['dark_blocks'] = dark_blocks(scr, f, am)
                rows[k] = r
            rows['_sdr_shadow_contrast'] = sdr_shadow_contrast(f)
            entry[tag] = dict(frame0=rows, temporal=temporal(frames, NAMES))
            if tag == 'clean':
                tiles.append(tile(m.sdr_reference(f), f'{name}: SDR'))
                tiles += [tile(ref if k == 'v10' else screen(out, k), f'{name}: {k}') for k in view]
        result['scenes'][name] = entry
        print(f'{name} done ({time.time() - t0:.0f} s)', flush=True)
    HS.sheet(tiles, 1 + len(view), os.path.join(out_dir, 'scenes_H2.png'))

    # Caminandes: midtones, shadows, artefacts (measured only; nothing is set from it)
    src = L.caminandes(root)
    stills = L.decode(src, 'fps=1/4,' + L.scale_filter(960, 540), 15, 960, 540)
    if quick:
        stills = stills[::4]
    per = {k: [] for k in NAMES}
    ctiles = []
    for i, f in enumerate(stills.astype(np.float64)):
        out = m.engine(f)
        ref = C.present(out, 'v10', H)
        for k in NAMES:
            scr = ref if k == 'v10' else screen(out, k)
            per[k].append(picture_stats(scr, ref, out))
        if i in ((2, 9) if not quick else (0, 1)):
            ctiles.append(tile(m.sdr_reference(f), 'SDR'))
            ctiles += [tile(ref if k == 'v10' else screen(out, k), k) for k in view]
    result['caminandes']['stills'] = {k: {q: (float(np.mean([r[q] for r in v if r[q] is not None]))
                                              if any(r[q] is not None for r in v) else None) for q in v[0]}
                                      for k, v in per.items()}
    result['caminandes']['sdr_shadow_contrast'] = sdr_shadow_contrast(stills.astype(np.float64)[len(stills) // 2])
    x, y, w, h = 1408, 416, 1024, 576           # the dark-sky crop of the earlier studies, native resolution
    crop = L.decode(src, L.scale_filter(w, h, (x, y, w, h)), 1, w, h, start=24.0)[0].astype(np.float64)
    whole = L.decode(src, L.scale_filter(960, 540), 1, 960, 540, start=24.0)[0].astype(np.float64)
    out = m.engine(crop, state=m.proxy_state(whole @ m.L709))
    dark = {}
    for k in NAMES:
        scr = screen(out, k)
        dark[k] = dict(banding=float(am.banding_score(HS.pq10(scr @ m.L2020))[0]),
                       blocks=dark_blocks(scr, crop, am, dark=0.45))
    result['caminandes']['dark_sky_crop'] = dark
    seq = L.decode(src, L.scale_filter(480, 270), 25 if quick else 60, 480, 270, start=10.4)
    result['caminandes']['temporal'] = temporal([s.astype(np.float64) for s in seq], NAMES)
    HS.sheet(ctiles, 1 + len(view), os.path.join(out_dir, 'caminandes_H2.png'))
    with open(os.path.join(out_dir, 'study.json'), 'w') as fh:
        json.dump(result, fh, indent=1)
    report(result)
    print(f'done ({time.time() - t0:.0f} s)')


def fmt(v, f='{:+.2f}'):
    return '-' if v is None else f.format(v)


def report(r):
    print('\nscenes, frame 0, clean | x264:  overflow  hue_err  sat_kept  lum_vs_v10  mid_vs_v10  midtone_moved  '
          'shadow_contrast  banding  flat@ceiling')
    for name, e in r['scenes'].items():
        for tag in ('clean', 'x264crf34'):
            rows = e[tag]['frame0']
            sc = rows['_sdr_shadow_contrast']
            print(f'  {name} {tag} (SDR shadow contrast bt1886 {sc["bt1886"]:.2f}, mac {sc["mac_1961"]:.2f})')
            for k in NAMES:
                q = rows[k]
                db = q.get('dark_blocks')
                extra = f'  darkstep {db["grid_step_pq"]:.2f} ratio {db["grid_ratio"]:.2f}' if db else ''
                t = e[tag]['temporal'][k]
                print(f'    {k:13s} {q["overflow"]:.3f}  {fmt(q["hue_err_deg"], "{:.1f}")}  {fmt(q["sat_kept"], "{:.2f}")}  '
                      f'{fmt(q["lum_vs_v10_stops"])}  {q["mid_vs_v10"]:+.3f}  {q["midtone_moved"]:.3f}  '
                      f'{q["shadow_contrast"]:.2f}  {q["banding"]:.3f}  {q["flat_at_ceiling"]:.4f}  '
                      f'temporal {t["cells"]:.2f}/{t["pixels"]:.2f}{extra}')
    c = r['caminandes']
    print('\nCaminandes stills (mean of 15):  mid_vs_v10  midtone_moved  moved  overflow  shadow_contrast  flat@ceiling')
    print('  SDR shadow contrast', c['sdr_shadow_contrast'])
    for k, q in c['stills'].items():
        print(f'    {k:13s} {q["mid_vs_v10"]:+.3f}  {q["midtone_moved"]:.3f}  {q["moved"]:.3f}  {q["overflow"]:.4f}  '
              f'{q["shadow_contrast"]:.2f}  {q["flat_at_ceiling"]:.4f}  temporal {c["temporal"][k]["cells"]:.2f}/{c["temporal"][k]["pixels"]:.2f}')
    print('  dark-sky crop:', {k: (round(v['banding'], 3), None if not v['blocks'] else round(v['blocks']['grid_step_pq'], 2))
                               for k, v in c['dark_sky_crop'].items()})
    print('\ncolour sweep at the top (hue error deg / saturation kept / luminance):')
    for key_, row in r['sweep'].items():
        if key_.endswith('@1.0') or key_.endswith('@0.95'):
            print(f'  {key_:12s}', '  '.join(f'{k} {v["hue_err"]:.1f}/{v["sat"]:.2f}/{v["lum"]:.2f}' for k, v in row.items()
                                              if k in ('v10', 'huesafe', 'huesafe1')))


if __name__ == '__main__':
    main(sys.argv[1:])
