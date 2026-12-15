"""Full-resolution artifact measures for off | on output clips (upgrade item 1, M1).

Why. Tune scores every window on a ~320 px wide proxy (PreparedEvaluationPlan.proxyWidth). A 4K frame shrinks
twelvefold there, so 8x8 block steps, 1-2 code banding plateaus and cell-sized flicker average away; the spatial
deblock V-64 moved the Tune score by only -4.1e-6. These measures run on the output at the source's own resolution,
next to Tune and not inside its score, and also report the same measures on a 1/12 area-averaged copy (the "proxy
view"), so a run shows directly what the proxy cannot see.

Measures (output in 10-bit PQ codes, source in 8-bit codes):

- banding: a CAMBI-style score (after Netflix CAMBI, Tandon et al. 2021). NOT bit-identical to libvmaf's cambi; use
  libvmaf (--feature cambi) on the Mac for the published score. Per frame and per scale (5 scales, 2x
  decimation): a pixel counts only where its 7x7 neighbourhood is mostly flat (zero-derivative mask, as in CAMBI);
  inside a 65x65 window, with p(v) = share of masked window pixels at the pixel's code v, the c-value is
  max over d in 1..4 and both signs of  d * p(v) * p(v+-d) / (p(v) + p(v+-d)),  counted only when no masked window
  pixel holds a code strictly between v and v+-d (a contour, not a ramp). The frame score is the mean over scales of
  the mean of the top 20% c-values (all pixels); coarser scales decimate (every other pixel) the image and the
  full-resolution mask, as CAMBI does. 0 = no plateau steps; larger = wider, more common or taller steps.
  Read it as a relative measure (off against on, v9 against v10), not against Netflix's SDR thresholds.
- blockiness: threshold-free grid ratio inside the source flat mask (aligned 32 px source blocks spanning <= 1
  code, the same mask as metrics.py and flicker_mc.py): mean |step| across boundaries x = 0 mod 8 (and y) divided
  by the mean |step| elsewhere. 1 = no block grid; above 1 = steps sit on the codec grid. Also with period 32.
- flicker: flicker_mc.py's FlickerMeter (branch flicker-mc), unchanged; read `mc_lf`.
- difference: mean |on - off| in codes over the whole crop, full resolution and proxy view. How far apart the two
  outputs are at all at each resolution.

Command line (input = an off | 16 px gap | on clip as written by HDRSample --clip, or by standin_clip.py):
    python3 -I tools/artifact-metrics/artifact_metrics.py CLIP SOURCE x,y,w,h [--from 1] [--frames 1200]
        [--banding-every 4] [--proxy 12] [--json out.json] [--names off,on]
"""
import argparse
import json
import os
import subprocess
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'deblock-reference'))
import flicker_mc  # noqa: E402  (branch flicker-mc, tools/deblock-reference)

GAP = 16
BAND_WINDOW = 65
BAND_SCALES = 5
BAND_MAX_CONTRAST = 4
BAND_TOPK = 0.2
MASK_SIZE = 7
MASK_SHARE = 0.5


# --- helpers -------------------------------------------------------------------------------------------------------

def box_sum(a, size):
    """size x size box sum with the window cut at the edges (integral image)."""
    a = np.asarray(a, dtype=np.float64)
    r = size // 2
    h, w = a.shape
    integral = np.zeros((h + 1, w + 1))
    integral[1:, 1:] = a.cumsum(0).cumsum(1)
    y0 = np.clip(np.arange(h) - r, 0, h)[:, None]
    y1 = np.clip(np.arange(h) + r + 1, 0, h)[:, None]
    x0 = np.clip(np.arange(w) - r, 0, w)[None, :]
    x1 = np.clip(np.arange(w) + r + 1, 0, w)[None, :]
    return integral[y1, x1] - integral[y0, x1] - integral[y1, x0] + integral[y0, x0]


def area_down(a, factor):
    """Mean of factor x factor blocks (edges cropped to a whole number of blocks)."""
    a = np.asarray(a, dtype=np.float64)
    h, w = (a.shape[0] // factor) * factor, (a.shape[1] // factor) * factor
    return a[:h, :w].reshape(h // factor, factor, w // factor, factor).mean(axis=(1, 3))


# --- banding (CAMBI-style) -----------------------------------------------------------------------------------------

def zero_derivative_mask(img, size=MASK_SIZE, share=MASK_SHARE):
    """True where at least `share` of the size x size neighbourhood has a zero right and down derivative."""
    img = np.asarray(img)
    zd = np.zeros(img.shape, dtype=bool)
    zd[:-1, :-1] = (img[:-1, :-1] == img[:-1, 1:]) & (img[:-1, :-1] == img[1:, :-1])
    count = box_sum(zd, size)
    area = box_sum(np.ones(img.shape), size)
    return count >= share * area


def c_values(img, mask, window=BAND_WINDOW, max_contrast=BAND_MAX_CONTRAST):
    """Per-pixel c-value of an integer code image (0 outside the mask)."""
    img = np.asarray(img, dtype=np.int64)
    levels = np.unique(img[mask])
    c = np.zeros(img.shape)
    if levels.size < 2:
        return c
    total = box_sum(mask, window)
    total = np.maximum(total, 1.0)
    share = {}
    lo, hi = int(levels.min()), int(levels.max())
    # Shares of every code from lo - max_contrast to hi + max_contrast (absent codes are 0).
    for v in range(lo, hi + 1):
        ind = mask & (img == v)
        if ind.any():
            share[v] = box_sum(ind, window) / total
    zero = np.zeros(img.shape)
    get = lambda v: share.get(v, zero)
    for v in levels:
        v = int(v)
        here = mask & (img == v)
        if not here.any():
            continue
        p0 = get(v)[here]
        best = np.zeros(p0.shape)
        for sign in (1, -1):
            between_empty = np.ones(p0.shape, dtype=bool)
            for d in range(1, max_contrast + 1):
                pd = get(v + sign * d)[here]
                val = d * p0 * pd / np.maximum(p0 + pd, 1e-12)
                best = np.where(between_empty & (pd > 0), np.maximum(best, val), best)
                between_empty &= pd <= 0
        c[here] = best
    return c


def banding_score(img, scales=BAND_SCALES, window=BAND_WINDOW, topk=BAND_TOPK, mask_size=MASK_SIZE):
    """CAMBI-style frame score of an integer code image, and the per-scale pooled values. As in CAMBI, the coarser
    scales are plain 2x decimations (every other pixel) of the image and of the full-resolution mask, so dither and
    grain stay unflat at every scale instead of averaging into new plateaus."""
    img = np.rint(np.asarray(img, dtype=np.float64))
    if min(img.shape) < mask_size + 1:
        return 0.0, []
    mask0 = zero_derivative_mask(img, mask_size)
    per_scale = []
    for s in range(scales):
        step = 2 ** s
        cur, mask = img[::step, ::step], mask0[::step, ::step]
        if min(cur.shape) < mask_size + 1:
            break
        c = c_values(cur, mask, window)
        flat = np.sort(c.ravel())
        k = max(1, int(round(topk * flat.size)))
        per_scale.append(float(flat[-k:].mean()))
    return (float(np.mean(per_scale)) if per_scale else 0.0), per_scale


# --- blockiness ----------------------------------------------------------------------------------------------------

def grid_ratio(y, mask, period=8):
    """Mean |adjacent step| on grid boundaries (coordinate = 0 mod period) / mean |step| elsewhere, inside the
    mask (both pixels). Returns (ratio, on-grid mean, off-grid mean); nan when either side is empty."""
    y = np.asarray(y, dtype=np.float64)
    dx = np.abs(np.diff(y, axis=1))
    dy = np.abs(np.diff(y, axis=0))
    mx = mask[:, 1:] & mask[:, :-1]
    my = mask[1:, :] & mask[:-1, :]
    gx = (np.arange(1, y.shape[1]) % period == 0)[None, :]
    gy = (np.arange(1, y.shape[0]) % period == 0)[:, None]
    on = np.concatenate([dx[mx & gx], dy[my & gy]])
    off = np.concatenate([dx[mx & ~gx], dy[my & ~gy]])
    if on.size == 0 or off.size == 0:
        return float('nan'), float('nan'), float('nan')
    a, b = float(on.mean()), float(off.mean())
    return (a / b if b > 0 else float('inf')), a, b


# --- the meter -----------------------------------------------------------------------------------------------------

class ArtifactMeter:
    """add(source, {'off': Y, 'on': Y}) frame by frame; summary() gives every measure per name, full resolution
    and proxy view, plus on/off ratios."""

    def __init__(self, names=('off', 'on'), proxy=12, banding_every=4, tile=64, search=8):
        self.names = list(names)
        self.proxy = proxy
        self.banding_every = max(1, int(banding_every))
        self.flicker = flicker_mc.FlickerMeter(self.names, tile=tile, search=search)
        self.t = 0
        self.rows = []
        self.prev_proxy = None

    def add(self, source, frames):
        source = np.asarray(source, dtype=np.float64)
        frames = {k: np.asarray(frames[k], dtype=np.float64) for k in self.names}
        self.flicker.add(source, frames)
        flat = flicker_mc.flat_mask(source)
        row = {'t': self.t, 'flat_share': float(flat.mean())}
        proxies = {k: area_down(frames[k], self.proxy) for k in self.names}
        do_band = self.t % self.banding_every == 0
        for k in self.names:
            y = frames[k]
            for p in (8, 32):
                r, _, _ = grid_ratio(y, flat, p)
                row[f'{k}_grid{p}'] = r
            if do_band:
                row[f'{k}_banding'], _ = banding_score(y)
                # Proxy view: Tune renders proxy-size frames; the area mean of the full-resolution output is the most
                # it could see of these artifacts. Re-quantized to whole codes like any 10-bit frame.
                row[f'{k}_banding_proxy'], _ = banding_score(np.rint(proxies[k]))
            if self.prev_proxy is not None:
                row[f'{k}_proxy_temporal'] = float(np.abs(proxies[k] - self.prev_proxy[k]).mean())
        if 'off' in frames:
            for k in self.names:
                if k == 'off':
                    continue
                row[f'{k}_diff_full'] = float(np.abs(frames[k] - frames['off']).mean())
                row[f'{k}_diff_proxy'] = float(np.abs(proxies[k] - proxies['off']).mean())
        self.prev_proxy = proxies
        self.rows.append(row)
        self.t += 1

    def summary(self):
        def mean(key):
            v = [r[key] for r in self.rows if key in r and np.isfinite(r[key])]
            return float(np.mean(v)) if v else float('nan')

        out = {'frames': self.t, 'flat_share': mean('flat_share'), 'per_name': {}}
        fl = self.flicker.summary() if self.t > 1 else None
        for k in self.names:
            d = {
                'banding': mean(f'{k}_banding'),
                'banding_proxy': mean(f'{k}_banding_proxy'),
                'grid8': mean(f'{k}_grid8'),
                'grid32': mean(f'{k}_grid32'),
                'proxy_temporal': mean(f'{k}_proxy_temporal'),
            }
            if k != 'off':
                d['diff_full'] = mean(f'{k}_diff_full')
                d['diff_proxy'] = mean(f'{k}_diff_proxy')
            if fl is not None:
                d['flicker'] = fl['per_name'][k]
            out['per_name'][k] = d
        if fl is not None:
            out['flicker_motion'] = {key: fl[key] for key in ('pairs', 'cuts', 'unreliable_tiles', 'median_motion_px')}
        return out


def ratios(summary, on='on', off='off'):
    a, b = summary['per_name'][on], summary['per_name'][off]
    r = lambda x, y: (x / y) if (y and np.isfinite(x) and np.isfinite(y) and y != 0) else float('nan')
    out = {key: r(a[key], b[key]) for key in ('banding', 'banding_proxy', 'grid8', 'grid32', 'proxy_temporal')}
    if a.get('flicker') and b.get('flicker'):
        for key in ('mc_lf', 'legacy_changed', 'legacy_mean', 'mc_mean'):
            if key in a['flicker'] and key in b['flicker']:
                out[f'flicker_{key}'] = r(a['flicker'][key], b['flicker'][key])
    return out


def format_summary(s, names):
    lines = [f"frames {s['frames']}, flat share {s['flat_share']:.3f}"]
    head = f"{'':10s}{'banding':>9s}{'band@proxy':>11s}{'grid8':>8s}{'grid32':>8s}{'mc_lf':>9s}{'diff':>9s}{'diff@proxy':>11s}"
    lines.append(head + '   (10-bit PQ codes; banding is CAMBI-style)')
    for k in names:
        d = s['per_name'][k]
        lf = d.get('flicker', {}) or {}
        lines.append(f"{k:10s}{d['banding']:9.4f}{d['banding_proxy']:11.4f}{d['grid8']:8.3f}{d['grid32']:8.3f}"
                     f"{lf.get('mc_lf', float('nan')):9.4f}{d.get('diff_full', float('nan')):9.4f}"
                     f"{d.get('diff_proxy', float('nan')):11.4f}")
    return '\n'.join(lines)


# --- command line --------------------------------------------------------------------------------------------------

def read_clip_halves(clip, w, h, frames, gap=GAP):
    width = 2 * w + gap
    return flicker_mc._reader(['ffmpeg', '-v', 'error', '-i', clip, '-frames:v', str(frames),
                               '-f', 'rawvideo', '-pix_fmt', 'gray10le', '-'], width * h * 2)


def read_source(source, x, y, w, h, start, frames):
    return flicker_mc._reader(['ffmpeg', '-v', 'error', '-ss', str(start), '-i', source, '-frames:v', str(frames),
                               '-vf', f'crop={w}:{h}:{x}:{y}', '-f', 'rawvideo', '-pix_fmt', 'gray', '-'], w * h)


def main(argv=None):
    ap = argparse.ArgumentParser(description='Full-resolution banding, blockiness and flicker of an off | on clip.')
    ap.add_argument('clip', help='off | 16-px gap | on clip (HDRSample --clip, or standin_clip.py)')
    ap.add_argument('source', help='the SDR source the clip was made from')
    ap.add_argument('crop', help='x,y,w,h as given to HDRSample --crop')
    ap.add_argument('--from', dest='start', type=float, default=1.0)
    ap.add_argument('--frames', type=int, default=1200)
    ap.add_argument('--banding-every', type=int, default=4, help='banding on every Nth frame (slowest measure)')
    ap.add_argument('--proxy', type=int, default=12, help='proxy-view factor (3840 / 320 = 12)')
    ap.add_argument('--json')
    args = ap.parse_args(argv)
    x, y, w, h = [int(v) for v in args.crop.split(',')]
    clip = read_clip_halves(args.clip, w, h, args.frames)
    src = read_source(args.source, x, y, w, h, args.start, args.frames)
    meter = ArtifactMeter(['off', 'on'], proxy=args.proxy, banding_every=args.banding_every)
    n = 0
    try:
        for a, b in zip(clip, src):
            Y = np.frombuffer(a, '<u2').reshape(h, 2 * w + GAP).astype(np.float64)
            s = np.frombuffer(b, np.uint8).reshape(h, w)
            meter.add(s, {'off': Y[:, :w], 'on': Y[:, w + GAP:]})
            n += 1
            if n % 50 == 0:
                print(f'{n} frames', file=sys.stderr)
    finally:
        clip.close()
        src.close()
    s = meter.summary()
    print(format_summary(s, ['off', 'on']))
    r = ratios(s)
    print('on/off    ' + ', '.join(f'{k} {v:.3f}' for k, v in r.items()))
    if args.json:
        with open(args.json, 'w') as f:
            json.dump({'clip': os.path.basename(args.clip), 'source': os.path.basename(args.source),
                       'crop': [x, y, w, h], 'from': args.start, 'summary': s, 'ratios': r,
                       'per_frame': meter.rows}, f, indent=1)


if __name__ == '__main__':
    main()
