"""Clipped lights (v10 research spike, Tune only, cached frames only; nothing is decoded).

Question: inside clipped and near-clipped SDR regions, can the HDR master's brightness be predicted from the shape and
surroundings of the bright region, as classic inverse tone mapping does it (expand maps, brightness enhancement,
light source / specular / bright diffuse distinction)? A pointwise table such as calibrated-v9-youtube's 17^3 LUT cannot
separate these pixels: they share one SDR code.

Frames, units and masks are spatial_ceiling.py's: the trim fit's cache (.build/tmp/youtube-trim-fit/), 9 per Tune upload
of youtube-4k-v3, 256x144 R'G'B' area-downscaled from 4K (one pixel is 15x15 at 4K: small lamps and speculars are
averaged away, so only broad bright regions are seen; areas and distances below are in these coarse pixels); pairs whose
luma planes correlate below 0.9 dropped. r = v9's residual, log2(master / v9) luminance with the pooled median level
removed (spatial_ceiling.frame_maps / pooled_level). Score = mean |r| over an upload's masked pixels, then mean over the
32 uploads. v9's table was fitted on these same uploads (in-sample) and the pooled level includes every upload.

Bright region at threshold T: pixels whose largest SDR channel is >= T (T = 0.98 is "clipped"), labelled on the whole
frame (8-connected; numpy label propagation), scored only where the mask holds. Per region / pixel:
- area (coarse pixels); distance to the rim d by iterative erosion alternating 4- and 8-neighbourhoods (octagonal
  approximation of Euclidean; d = 1 is the rim; the frame border is not a rim: edge-replicated padding); d / max d;
- rim: the 1-2 px ring outside the region (labels grown outward, nearest region wins): mean SDR saturation and the hue
  class of its mean R'G'B' (neutral if its saturation < 0.2, else the nearest of R/Y/G/C/B/M);
- surround: the ring 3-8 px outside: mean code luma;
- the pixel's own code luma, saturation and largest channel.

Rows:
1. Sanity: v9 overall, clipped pixel share, clipped error share and v9's error inside clipped pixels
   (spatial_ceiling.py's aggregation), checked against spatial-ceiling-v1.json; the script stops on a mismatch.
2. Ceilings within the bright region (all in-sample oracles, nested): best constant per upload, per frame, per frame and
   distance bin (absolute d, and d / max d), per region (also reported for regions of >= 10 px, since a 1-px region is
   fitted exactly). Each also as the overall score with the rest of the frame left at v9.
3. Signed trends (T = 0.98): binned medians of r by area, d, d / max d, rim saturation, rim hue, surround luma; raw and
   frame-centred (r minus the frame's median over its clipped pixels, which removes per-frame / per-video grading).
   Spread = IQR over uploads of per-upload bin medians. Per-upload contrasts of the centred r (core d >= 3 minus rim
   d = 1, core d >= 3 minus d = 2, small < 16 px minus broad >= 256 px, saturated rim minus neutral rim, dark minus bright
   surround) with the number of uploads of each sign and a two-sided sign test.
4. Honest prediction, leave one upload out: ridge on piecewise-linear hats (4 per feature) of the features above, for a
   correction added to v9 inside the region at T in {0.90, 0.95, 0.98}. Rows are weighted 1 / (upload's masked pixel
   count), so the loss matches the overall score; the target is r clipped to +-1.5. The intercept is penalised too, and
   the ridge grid ends at 1e6 (no change), so the strongest setting is v9 itself. Ridge strength (and, in one row, T)
   chosen by an inner leave-one-upload-out loop over the 31 training uploads on the overall L1 score. Held out: the whole
   scored upload (its pixels never enter the fit or the ridge choice). Variants: constant (intercept only, a static
   offset the LUT could absorb), pixel (own code luma, saturation, largest channel), shape (area, d, d / max d, rim
   saturation, surround luma), full (pixel + shape). The question is answered by full against pixel. An in-sample fit of
   each form over all 32 uploads at the smallest ridge gives its optimistic bound. Each row is also reported without
   the upload with the largest v9 error (0.45 against about 0.07 typical), with the median per-upload change and the
   number of uploads that improve.

Usage: python3 -I v10_clipped_lights.py REPO_ROOT [OUTPUT_JSON]
"""
import json
import math
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import spatial_ceiling as sc  # noqa: E402

THRESHOLDS = (0.90, 0.95, 0.98)
CLIPPED = sc.CLIPPED                     # 0.98
RING, SURROUND = 2, 8                    # rim ring 1..2 px, surround 3..8 px outside the region
HATS = 4
RIDGES = (1e-4, 1e-3, 1e-2, 0.1, 1.0, 10.0, 1e6)
TARGET_CLIP = 1.5
MIN_PIXELS = 20                          # per upload and bin, for per-upload medians and contrasts
BIG_REGION = 10                          # per-region oracle restricted to regions of at least this many px
OFF4 = ((-1, 0), (1, 0), (0, -1), (0, 1))
OFF8 = OFF4 + ((-1, -1), (-1, 1), (1, -1), (1, 1))
FEATURES = ('area', 'dnorm', 'dabs', 'rimsat', 'surround', 'x', 's', 'maxch')
VARIANTS = {'constant': (), 'pixel': ('x', 's', 'maxch'), 'shape': ('area', 'dnorm', 'dabs', 'rimsat', 'surround'),
            'full': FEATURES}
HUES = ('neutral', 'red', 'yellow', 'green', 'cyan', 'blue', 'magenta', 'none')


def shifted(a, pad_value=None):
    """The 8 neighbours of every pixel (edge-replicated or constant padding), in OFF8 order."""
    p = np.pad(a, 1, mode='edge') if pad_value is None else np.pad(a, 1, constant_values=pad_value)
    h, w = a.shape
    return [p[1 + dy:1 + dy + h, 1 + dx:1 + dx + w] for dy, dx in OFF8]


def components(bright):
    """8-connected labels 0..n-1 of `bright` (-1 elsewhere): min-label propagation with pointer jumping."""
    h, w = bright.shape
    big = h * w
    lab = np.where(bright, np.arange(big).reshape(h, w), big)
    while True:
        new = lab
        for nb in shifted(lab, big):
            new = np.minimum(new, nb)
        new = np.where(bright, new, big).ravel()
        for _ in range(4):
            valid = new < big
            new[valid] = new[new[valid]]
        new = new.reshape(h, w)
        if np.array_equal(new, lab):
            break
        lab = new
    out = np.full((h, w), -1)
    _, out[bright] = np.unique(lab[bright], return_inverse=True)
    return out


def rim_distance(bright):
    """Erosions survived (1 = rim), alternating 4- and 8-neighbourhood; the frame border is not a rim."""
    d = np.zeros(bright.shape, np.int32)
    cur, k = bright.copy(), 0
    while cur.any():
        k += 1
        d[cur] = k
        neighbours = shifted(cur)[:4] if k % 2 else shifted(cur)
        for nb in neighbours:
            cur = cur & nb
    return d


def grow(labels, steps):
    """Labels grown outward `steps` px (8-neighbourhood, larger label wins a tie); returns labels and step taken."""
    assigned = labels.copy()
    step = np.where(labels >= 0, 0, 99)
    for s in range(1, steps + 1):
        cand = np.max(np.stack(shifted(assigned, -1)), 0)
        newly = (assigned < 0) & (cand >= 0)
        assigned[newly] = cand[newly]
        step[newly] = s
    return assigned, step


def hue_class(rgb):
    """Hue class of mean R'G'B' rows: index into HUES."""
    r, g, b = rgb.T
    hi, lo = rgb.max(1), rgb.min(1)
    sat = (hi - lo) / np.maximum(hi, trim.SATURATION_FLOOR)
    angle = np.degrees(np.arctan2(np.sqrt(3) * (g - b), 2 * r - g - b)) % 360
    cls = 1 + (np.round(angle / 60).astype(int) % 6)
    return np.where(sat < 0.2, 0, cls)


def region_features(rgb, x, s, mask, threshold):
    """Per masked bright pixel: (positions in the masked vector, feature dict, region id, distance)."""
    maxch = rgb.max(-1)
    bright = maxch >= threshold
    if not bright.any():
        return None
    comp = components(bright)
    n = comp.max() + 1
    area = np.bincount(comp[bright], minlength=n)
    d = rim_distance(bright)
    dmax = np.zeros(n, np.int32)
    np.maximum.at(dmax, comp[bright], d[bright])
    grown, step = grow(comp, SURROUND)
    ring = (step >= 1) & (step <= RING)
    sur = (step > RING) & (step <= SURROUND)
    ring_n = np.bincount(grown[ring], minlength=n)
    ring_sat = np.bincount(grown[ring], weights=s[ring], minlength=n) / np.maximum(ring_n, 1)
    ring_rgb = np.stack([np.bincount(grown[ring], weights=rgb[..., c][ring], minlength=n) for c in range(3)], 1)
    ring_rgb /= np.maximum(ring_n, 1)[:, None]
    hue = np.where(ring_n > 0, hue_class(ring_rgb), len(HUES) - 1)
    ring_sat = np.where(ring_n > 0, ring_sat, 0.0)
    sur_n = np.bincount(grown[sur], minlength=n)
    sur_x = np.bincount(grown[sur], weights=x[sur], minlength=n) / np.maximum(sur_n, 1)
    sur_x = np.where(sur_n > 0, sur_x, float(x.mean()))
    keep = bright & mask
    position = np.flatnonzero(keep[mask])          # index into the masked vector
    c = comp[keep]
    features = {'area': area[c].astype(np.float32), 'd': d[keep].astype(np.float32),
                'dnorm': (d[keep] / dmax[c]).astype(np.float32), 'rimsat': ring_sat[c].astype(np.float32),
                'hue': hue[c].astype(np.int8), 'surround': sur_x[c].astype(np.float32),
                'x': x[keep].astype(np.float32), 's': s[keep].astype(np.float32),
                'maxch': maxch[keep].astype(np.float32)}
    return position.astype(np.int32), features, c.astype(np.int32)


def load(root, record):
    """sc.load's frames, reduced while streaming: masked v9 residual per frame plus region rows per threshold."""
    manifest = json.load(open(f'{root}/data_video/youtube-4k-v3/manifest.json'))
    uploads = sorted({p['video'] for p in manifest['pairs'] if p['split'] == 'tune'})
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    data, missing = {}, []
    for video in uploads:
        frames = []
        for index in range(len(trim.FRACTIONS)):
            paths = [f'{cache}/{video}_{role}_{index}.npy' for role in ('sdr', 'hdr')]
            if not all(os.path.exists(p) for p in paths):
                continue
            sdr, hdr = (np.load(p).astype(np.float64) / 65535 for p in paths)
            if np.corrcoef((sdr @ trim.L709).ravel(), (hdr @ trim.L2020).ravel())[0, 1] < 0.9:
                continue
            maps = sc.frame_maps(sdr, hdr, record)
            del hdr
            mask = maps['mask']
            s = trim.saturation(sdr)
            frame = {'index': index, 'v9': maps['v9'][mask].copy(), 'clipped': maps['clipped'][mask].copy(),
                     'regions': {T: region_features(sdr, maps['x'], s, mask, T) for T in THRESHOLDS}}
            frames.append(frame)
            del maps
        if frames:
            data[video] = frames
        else:
            missing.append(video)
        print(f'  loaded {video}: {len(frames)} frames', flush=True)
    if missing:
        raise SystemExit(f'trim-fit frame cache missing for {missing}; not decoding without asking')
    return data


def group_residual(values, groups):
    """values minus the median of their group."""
    order = np.lexsort((values, groups))
    g, v = groups[order], values[order]
    starts = np.flatnonzero(np.r_[True, g[1:] != g[:-1]])
    ends = np.r_[starts[1:], len(g)]
    median = 0.5 * (v[starts + (ends - starts - 1) // 2] + v[starts + (ends - starts) // 2])
    out = np.empty_like(values)
    out[order] = v - np.repeat(median, ends - starts)
    return out


def weighted_median(values, weights):
    order = np.argsort(values)
    cw = np.cumsum(weights[order])
    return float(values[order][np.searchsorted(cw, cw[-1] / 2)])


def hats(v, count=HATS):
    position = np.clip(v, 0, 1) * (count - 1)
    index = np.minimum(position.astype(int), count - 2)
    t = position - index
    out = np.zeros((v.size, count), np.float32)
    out[np.arange(v.size), index] = 1 - t
    out[np.arange(v.size), index + 1] = t
    return out


def scaled(f, threshold):
    """Features mapped to 0...1 for the hats."""
    return {'area': np.log2(f['area']) / 12, 'dnorm': f['dnorm'], 'dabs': np.log2(f['d']) / 4,
            'rimsat': f['rimsat'] / 0.6, 'surround': f['surround'], 'x': (f['x'] - 0.2) / 0.8, 's': f['s'],
            'maxch': (f['maxch'] - threshold) / (1 - threshold)}


def design(f, threshold, names):
    z = scaled(f, threshold)
    return np.hstack([np.ones((f['x'].size, 1), np.float32)] + [hats(z[n]) for n in names])


def sign_test(positive, n):
    if n == 0:
        return None
    k = min(positive, n - positive)
    return min(1.0, 2 * sum(math.comb(n, i) for i in range(k + 1)) / 2 ** n)


def main():
    root = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/v10-clipped-lights-v1.json'
    record = json.load(open(f'{root}/dataset/analysis/youtube-hlg-lut-v1.json'))
    data = load(root, record)
    videos = sorted(data)
    print(f'{len(videos)} Tune uploads, {sum(len(f) for f in data.values())} frame pairs', flush=True)
    level = float(np.median(np.concatenate([f['v9'] for v in videos for f in data[v]])))
    for v in videos:
        for f in data[v]:
            f['r'] = f['v9'] - level
            del f['v9']
    total_abs = {v: float(sum(np.abs(f['r']).sum() for f in data[v])) for v in videos}
    count = {v: int(sum(f['r'].size for f in data[v])) for v in videos}
    base = {v: total_abs[v] / count[v] for v in videos}
    base_mean = float(np.mean([base[v] for v in videos]))
    outlier = max(videos, key=lambda v: base[v])

    # 1. Sanity, spatial_ceiling.py's aggregation.
    share, err_share, err_in = [], [], []
    for v in videos:
        c = np.concatenate([f['clipped'] for f in data[v]])
        e = np.abs(np.concatenate([f['r'] for f in data[v]]))
        share.append(float(c.mean()))
        err_share.append(float(e[c].sum() / e.sum()) if c.any() else 0.0)
        if c.any():
            err_in.append(float(e[c].mean()))
    sanity = {'v9': base_mean, 'clippedPixelShare': float(np.mean(share)), 'clippedErrorShare': float(np.mean(err_share)),
              'v9ErrorInClipped': float(np.mean(err_in))}
    reference = json.load(open(f'{root}/dataset/analysis/spatial-ceiling-v1.json'))
    expected = {'v9': reference['rows']['v9'], 'clippedPixelShare': reference['clipped']['pixelShare'],
                'clippedErrorShare': reference['clipped']['v9ErrorShare'],
                'v9ErrorInClipped': reference['clipped']['v9ErrorInClipped']}
    sanity['matchesSpatialCeilingV1'] = all(abs(sanity[k] - expected[k]) < 1e-6 for k in expected)
    print('sanity against spatial-ceiling-v1.json (printed as there, round 4):',
          {k: (round(sanity[k], 4), round(expected[k], 4)) for k in expected}, 'match', sanity['matchesSpatialCeilingV1'],
          flush=True)
    if not sanity['matchesSpatialCeilingV1']:
        raise SystemExit('does not reproduce spatial-ceiling-v1; stopping')

    # Region rows per threshold and upload.
    rows = {T: {} for T in THRESHOLDS}
    for T in THRESHOLDS:
        for v in videos:
            parts = [(fi, f['r'][reg[0]], reg[1], reg[2]) for fi, f in enumerate(data[v])
                     if (reg := f['regions'][T]) is not None and reg[0].size]
            if not parts:
                continue
            r = np.concatenate([p[1] for p in parts])
            frame_id = np.concatenate([np.full(p[1].size, p[0]) for p in parts])
            region_id = np.concatenate([p[0] * 100000 + p[3] for p in parts])
            feats = {k: np.concatenate([p[2][k] for p in parts]) for k in parts[0][2]}
            rows[T][v] = {'r': r, 'frame': frame_id, 'region': region_id, 'f': feats}
    for v in videos:
        for f in data[v]:
            del f['regions']

    def overall(v, region_abs_sum, T):
        own = float(np.abs(rows[T][v]['r']).sum()) if v in rows[T] else 0.0
        return (total_abs[v] - own + region_abs_sum) / count[v]

    # 2. Ceilings.
    ceilings = {}
    dbins = np.array([1, 2, 3, 4, 6, 9, 1e9])
    nbins = np.array([0, 0.25, 0.5, 0.75, 1.0001])
    for T in THRESHOLDS:
        names = ['v9', 'per-upload constant', 'per-frame constant', 'per-frame f(d)', 'per-frame f(d / max d)',
                 'per-region constant', f'per-region constant, regions >= {BIG_REGION} px only']
        inside = {n: [] for n in names}
        whole = {n: [] for n in names}
        pixel_share, error_share, small_share = [], [], []
        for v in videos:
            if v not in rows[T]:
                for n in names:
                    whole[n].append(base[v])
                pixel_share.append(0.0)
                error_share.append(0.0)
                continue
            rw = rows[T][v]
            r, fr, rg = rw['r'], rw['frame'], rw['region']
            d, dn, area = rw['f']['d'], rw['f']['dnorm'], rw['f']['area']
            big = area >= BIG_REGION
            residual = {
                'v9': r,
                'per-upload constant': r - np.median(r),
                'per-frame constant': group_residual(r, fr),
                'per-frame f(d)': group_residual(r, fr * 100 + np.digitize(d, dbins)),
                'per-frame f(d / max d)': group_residual(r, fr * 100 + np.digitize(dn, nbins)),
                'per-region constant': group_residual(r, rg),
                f'per-region constant, regions >= {BIG_REGION} px only': np.where(big, group_residual(r, rg), r),
            }
            for n in names:
                inside[n].append(float(np.abs(residual[n]).mean()))
                whole[n].append(overall(v, float(np.abs(residual[n]).sum()), T))
            pixel_share.append(r.size / count[v])
            error_share.append(float(np.abs(r).sum()) / total_abs[v])
            small_share.append(float((~big).mean()))
        ceilings[T] = {'pixelShare': float(np.mean(pixel_share)), 'v9ErrorShare': float(np.mean(error_share)),
                       f'shareInRegionsBelow{BIG_REGION}px': float(np.mean(small_share)),
                       'inside': {n: float(np.mean(inside[n])) for n in names},
                       'overall': {n: float(np.mean(whole[n])) for n in names}}
        print(f'ceilings, T = {T} (in-sample oracles; pixel share {ceilings[T]["pixelShare"]:.1%}, '
              f'error share {ceilings[T]["v9ErrorShare"]:.1%}, '
              f'share in regions < {BIG_REGION} px {ceilings[T][f"shareInRegionsBelow{BIG_REGION}px"]:.1%}):')
        for n in names:
            print(f'  {n:44s} inside {ceilings[T]["inside"][n]:.4f}  overall {ceilings[T]["overall"][n]:.4f} '
                  f'({1 - ceilings[T]["overall"][n] / base_mean:+.1%})', flush=True)

    # 3. Signed trends at T = 0.98.
    T = CLIPPED
    tv = [v for v in videos if v in rows[T]]
    for v in tv:
        rows[T][v]['rc'] = group_residual(rows[T][v]['r'], rows[T][v]['frame'])
    binnings = {
        'area (px)': ('area', [1, 2, 4, 16, 49, 256, 1024, 1e9], ['1', '2-3', '4-15', '16-48', '49-255', '256-1023', '>=1024']),
        'd (rim = 1)': ('d', [1, 2, 3, 4, 6, 9, 1e9], ['1', '2', '3', '4-5', '6-8', '>=9']),
        'd / max d': ('dnorm', [0, 0.34, 0.67, 0.999, 2], ['<0.34', '0.34-0.67', '0.67-0.999', '1 (core)']),
        'rim saturation': ('rimsat', [0, 0.1, 0.2, 0.35, 0.5, 2], ['<0.1', '0.1-0.2', '0.2-0.35', '0.35-0.5', '>=0.5']),
        'rim hue': ('hue', list(range(len(HUES) + 1)), list(HUES)),
        'surround luma': ('surround', [0, 0.1, 0.2, 0.35, 0.5, 0.7, 2], ['<0.1', '0.1-0.2', '0.2-0.35', '0.35-0.5', '0.5-0.7', '>=0.7']),
        'own saturation': ('s', [0, 0.1, 0.3, 0.6, 2], ['<0.1', '0.1-0.3', '0.3-0.6', '>=0.6']),
    }
    trends = {}
    print('signed trends inside clipped pixels (r > 0: master brighter than v9). raw | frame-centred: '
          'median over uploads of per-upload medians [IQR over uploads], uploads; pooled pixel share', flush=True)
    for title, (key, edges, labels) in binnings.items():
        trends[title] = []
        print(f'  {title}')
        for b, label in enumerate(labels):
            lo, hi = edges[b], edges[b + 1]
            entry = {'bin': label, 'raw': [], 'centred': []}
            share_b, pooled_v, pooled_w = [], [], []
            for v in tv:
                rw = rows[T][v]
                sel = (rw['f'][key] >= lo) & (rw['f'][key] < hi)
                share_b.append(float(sel.mean()))
                if sel.any():
                    pooled_v.append(rw['r'][sel])
                    pooled_w.append(np.full(sel.sum(), 1.0 / rw['r'].size))
                if sel.sum() >= MIN_PIXELS:
                    entry['raw'].append(float(np.median(rw['r'][sel])))
                    entry['centred'].append(float(np.median(rw['rc'][sel])))
            stats = {'bin': label, 'pixelShare': float(np.mean(share_b)), 'uploads': len(entry['raw']),
                     'pooledMedian': weighted_median(np.concatenate(pooled_v), np.concatenate(pooled_w)) if pooled_v else None}
            for kind in ('raw', 'centred'):
                if entry[kind]:
                    q = np.percentile(entry[kind], [25, 50, 75])
                    stats[kind] = {'median': float(q[1]), 'q25': float(q[0]), 'q75': float(q[2])}
            trends[title].append(stats)
            if 'raw' in stats:
                print(f'    {label:12s} raw {stats["raw"]["median"]:+.3f} [{stats["raw"]["q25"]:+.3f},{stats["raw"]["q75"]:+.3f}]'
                      f' | centred {stats["centred"]["median"]:+.3f} [{stats["centred"]["q25"]:+.3f},'
                      f'{stats["centred"]["q75"]:+.3f}]  n={stats["uploads"]:2d}  share {stats["pixelShare"]:.1%}')
            else:
                print(f'    {label:12s} (fewer than {MIN_PIXELS} px in every upload)  share {stats["pixelShare"]:.1%}')
    contrasts_def = {
        'core d>=3 minus rim d=1': (lambda f: f['d'] >= 3, lambda f: f['d'] == 1),
        'core d>=3 minus d=2': (lambda f: f['d'] >= 3, lambda f: f['d'] == 2),
        'small <16 px minus broad >=256 px': (lambda f: f['area'] < 16, lambda f: f['area'] >= 256),
        'small <49 px minus broad >=49 px': (lambda f: f['area'] < 49, lambda f: f['area'] >= 49),
        'saturated rim >=0.35 minus neutral rim <0.15': (lambda f: f['rimsat'] >= 0.35, lambda f: f['rimsat'] < 0.15),
        'dark surround <0.15 minus bright >=0.4': (lambda f: f['surround'] < 0.15, lambda f: f['surround'] >= 0.4),
    }
    contrasts = {}
    print('per-upload contrasts of the frame-centred residual (log2; > 0: first group brighter in the master, relative to v9):')
    for name, (a, b) in contrasts_def.items():
        values = []
        for v in tv:
            rw = rows[T][v]
            sa, sb = a(rw['f']), b(rw['f'])
            if sa.sum() >= MIN_PIXELS and sb.sum() >= MIN_PIXELS:
                values.append(float(np.median(rw['rc'][sa]) - np.median(rw['rc'][sb])))
        if not values:
            contrasts[name] = {'uploads': 0}
            continue
        q = np.percentile(values, [25, 50, 75])
        pos = int(sum(x > 0 for x in values))
        contrasts[name] = {'median': float(q[1]), 'q25': float(q[0]), 'q75': float(q[2]), 'uploads': len(values),
                           'positive': pos, 'signTestP': sign_test(pos, len(values)), 'perUpload': values}
        print(f'  {name:46s} {q[1]:+.3f} [{q[0]:+.3f},{q[2]:+.3f}]  positive {pos}/{len(values)}  '
              f'p {contrasts[name]["signTestP"]:.3g}', flush=True)
    signed_level = {'pooledMedian': weighted_median(np.concatenate([rows[T][v]['r'] for v in tv]),
                                                    np.concatenate([np.full(rows[T][v]['r'].size, 1.0 / rows[T][v]['r'].size) for v in tv])),
                    'perUploadMedians': {v: float(np.median(rows[T][v]['r'])) for v in tv}}
    pm = np.array(list(signed_level['perUploadMedians'].values()))
    signed_level.update({'medianOverUploads': float(np.median(pm)), 'q25': float(np.percentile(pm, 25)),
                         'q75': float(np.percentile(pm, 75)), 'positive': int((pm > 0).sum()), 'uploads': len(pm)})
    print(f'  signed level inside clipped: median over uploads {signed_level["medianOverUploads"]:+.3f} '
          f'[{signed_level["q25"]:+.3f},{signed_level["q75"]:+.3f}], positive {signed_level["positive"]}/{len(pm)}')

    # 4. Honest prediction, leave one upload out with an inner leave-one-upload-out ridge choice.
    models = {}
    held = {}            # (T, variant) -> {v: overall error}
    inner_scores = {}    # (T, variant) -> {held v: {ridge: inner mean overall}} for the joint T choice
    for T in THRESHOLDS:
        tv = [v for v in videos if v in rows[T]]
        for variant, names in VARIANTS.items():
            X = {v: design(rows[T][v]['f'], T, names) for v in tv}
            y = {v: np.clip(rows[T][v]['r'], -TARGET_CLIP, TARGET_CLIP) for v in tv}
            eq = {}
            for v in tv:
                w = 1.0 / count[v]
                Xv = X[v].astype(np.float64)
                eq[v] = (w * Xv.T @ Xv, w * Xv.T @ y[v])
            k = X[tv[0]].shape[1]
            A_all = sum(e[0] for e in eq.values())
            b_all = sum(e[1] for e in eq.values())

            def solve(exclude):
                A = A_all - sum(eq[u][0] for u in exclude if u in eq)
                b = b_all - sum(eq[u][1] for u in exclude if u in eq)
                return np.stack([np.linalg.solve(A + lam * np.eye(k), b) for lam in RIDGES], 1)   # (k, ridges)

            def overall_for(v, B):
                """Overall error of upload v for each column of B."""
                if v not in rows[T]:
                    return np.full(B.shape[1], base[v])
                pred = X[v] @ B.astype(np.float32)
                region = np.abs(rows[T][v]['r'][:, None] - pred).sum(0)
                return np.array([overall(v, float(s), T) for s in region])

            per_upload, chosen, inner = {}, {}, {}
            for v in videos:
                others = [u for u in videos if u != v]
                errs = np.zeros(len(RIDGES))
                for u in others:
                    errs += overall_for(u, solve([v, u]))
                errs /= len(others)
                inner[v] = errs
                j = int(np.argmin(errs))
                chosen[v] = RIDGES[j]
                per_upload[v] = float(overall_for(v, solve([v]))[j])
            held[(T, variant)] = per_upload
            inner_scores[(T, variant)] = inner
            B_in = solve([])[:, :1]
            in_sample = {v: float(overall_for(v, B_in)[0]) for v in videos}
            region_held, region_v9 = [], []
            for v in tv:
                region_v9.append(float(np.abs(rows[T][v]['r']).mean()))
                region_held.append((per_upload[v] - base[v]) * count[v] / rows[T][v]['r'].size + region_v9[-1])
            mean_held = float(np.mean([per_upload[v] for v in videos]))
            no_out = [v for v in videos if v != outlier]
            models[f'{T} {variant}'] = {
                'threshold': T, 'variant': variant, 'features': list(names),
                'overallHeldOut': mean_held, 'changeVsV9': mean_held / base_mean - 1,
                'overallHeldOutWithoutOutlier': float(np.mean([per_upload[v] for v in no_out])),
                'v9WithoutOutlier': float(np.mean([base[v] for v in no_out])),
                'insideHeldOut': float(np.mean(region_held)), 'insideV9': float(np.mean(region_v9)),
                'overallInSample': float(np.mean(list(in_sample.values()))),
                'improved': int(sum(per_upload[v] < base[v] - 1e-12 for v in videos)),
                'worse': int(sum(per_upload[v] > base[v] + 1e-12 for v in videos)),
                'medianPerUploadChange': float(np.median([per_upload[v] / base[v] - 1 for v in videos])),
                'ridgeChosen': {str(r): sum(1 for v in videos if chosen[v] == r) for r in RIDGES if any(chosen[v] == r for v in videos)},
                'perUpload': per_upload}
            m = models[f'{T} {variant}']
            print(f'  T {T} {variant:8s} held-out overall {mean_held:.4f} ({m["changeVsV9"]:+.2%}); without outlier '
                  f'{m["overallHeldOutWithoutOutlier"]:.4f} vs {m["v9WithoutOutlier"]:.4f}; inside {m["insideHeldOut"]:.4f} '
                  f'vs v9 {m["insideV9"]:.4f}; in-sample {m["overallInSample"]:.4f}; improved {m["improved"]}, '
                  f'worse {m["worse"]}; median per-upload change {m["medianPerUploadChange"]:+.2%}; ridge {m["ridgeChosen"]}', flush=True)
            del X, y, eq
    # Threshold and ridge chosen jointly in the inner loop, full and pixel variants.
    for variant in ('pixel', 'full'):
        picks = {}
        for v in videos:
            T, j = min(((T, j) for T in THRESHOLDS for j in range(len(RIDGES))),
                       key=lambda p: inner_scores[(p[0], variant)][v][p[1]])
            picks[v] = [T, RIDGES[j]]
        models[f'inner-chosen T {variant}'] = {'picks': picks}

    # Held-out score at the inner (T, ridge) choice: the outer solve for those choices only.
    for variant in ('pixel', 'full'):
        names = VARIANTS[variant]
        picks = models[f'inner-chosen T {variant}']['picks']
        scores = {}
        for T in THRESHOLDS:
            tv = [v for v in videos if v in rows[T]]
            need = [v for v in videos if picks[v][0] == T]
            if not need:
                continue
            eq = {}
            for v in tv:
                Xv = design(rows[T][v]['f'], T, names).astype(np.float64)
                yv = np.clip(rows[T][v]['r'], -TARGET_CLIP, TARGET_CLIP)
                eq[v] = (Xv.T @ Xv / count[v], Xv.T @ yv / count[v])
            A_all = sum(e[0] for e in eq.values())
            b_all = sum(e[1] for e in eq.values())
            k = A_all.shape[0]
            for v in need:
                A = A_all - (eq[v][0] if v in eq else 0)
                b = b_all - (eq[v][1] if v in eq else 0)
                beta = np.linalg.solve(A + picks[v][1] * np.eye(k), b)
                if v in rows[T]:
                    pred = design(rows[T][v]['f'], T, names) @ beta.astype(np.float32)
                    scores[v] = overall(v, float(np.abs(rows[T][v]['r'] - pred).sum()), T)
                else:
                    scores[v] = base[v]
        mean_held = float(np.mean([scores[v] for v in videos]))
        no_out = [v for v in videos if v != outlier]
        models[f'inner-chosen T {variant}'].update({
            'overallHeldOut': mean_held, 'changeVsV9': mean_held / base_mean - 1,
            'overallHeldOutWithoutOutlier': float(np.mean([scores[v] for v in no_out])),
            'improved': int(sum(scores[v] < base[v] - 1e-12 for v in videos)),
            'worse': int(sum(scores[v] > base[v] + 1e-12 for v in videos)),
            'thresholdChosen': {str(T): sum(1 for v in videos if picks[v][0] == T) for T in THRESHOLDS},
            'perUpload': scores})
        m = models[f'inner-chosen T {variant}']
        print(f'  inner-chosen T {variant:6s} held-out overall {mean_held:.4f} ({m["changeVsV9"]:+.2%}); improved '
              f'{m["improved"]}, worse {m["worse"]}; T chosen {m["thresholdChosen"]}', flush=True)

    kill = {'criterion': 'held-out overall at least 3% below v9', 'v9': base_mean, 'line': 0.97 * base_mean,
            'bestHeldOut': min((m['overallHeldOut'], k) for k, m in models.items() if 'overallHeldOut' in m)}
    print('kill line:', json.dumps(kill))
    json.dump({'version': 'v10-clipped-lights-v1', 'split': 'tune', 'manifest': 'data_video/youtube-4k-v3/manifest.json',
               'uploads': len(videos), 'framePairs': sum(len(f) for f in data.values()), 'units': 'mean |log2 luminance|',
               'pooledLevel': level, 'outlierUpload': outlier, 'v9PerUpload': base, 'sanity': sanity,
               'ceilings': {str(T): c for T, c in ceilings.items()}, 'trends': trends, 'contrasts': contrasts,
               'signedLevelInClipped': signed_level, 'models': models, 'kill': kill,
               'limits': ['256x144 frames area-downscaled from 4K: one pixel is 15x15 at 4K; small lamps and speculars '
                          'are averaged away; areas and distances are in coarse pixels', 'nine frames per upload',
                          'v9 table and the pooled level are in-sample on these uploads',
                          'luminance only; colour of light cores not measured',
                          'rim pixels (d = 1) are mixed after downscaling and may be misregistered']},
              open(output, 'w'), indent=2)


if __name__ == '__main__':
    main()
