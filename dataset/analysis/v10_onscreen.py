"""On-screen yardstick (v10 research, Tune only, cached frames only; nothing is decoded).

Question: every YouTube preset so far was chosen against the HDR master on an unlimited display. The owner watches on
a MacBook Air M2, EDR headroom H of at most 2.0. The player squeezes everything above SDR white into 1...H
(mapEDRLuminance, Sources/HDRPlayer/Shaders/Presentation.metal) from the preset's presentation peak
(HDRConfiguration.effectivePresentationPeak). Scored on what reaches that screen, against the master shown on the same
screen:
  Q1 does the ranking of plain decode / v6 / v8 / v9 change, and how do the gaps move;
  Q2 would another (youtubeOutputLevel, youtubePeakScale) pair with v9's table and curve do better at H;
  Q3 how far could a static pointwise correction fitted for the on-screen error go (a ceiling);
  Q4 how all of it depends on H (1.5, 2.0, 3.0, 8.0; plus unlimited).

Frames: the trim fit's cache (.build/tmp/youtube-trim-fit/), 9 per Tune upload of youtube-4k-v3, 256x144 R'G'B'
16-bit; a pair whose luma planes correlate below 0.9 is dropped; masks are spatial_ceiling.frame_maps' (master above
0.5 nits, code luma > 0.03). The script stops if the cache is missing for an upload; it never decodes.

Units: 1.0 = SDR white = 203.30556 nits (PresetStudy.scoringPaperWhiteNits). Master: fit_youtube_trim.master (HLG
display light at a 1000-nit peak) x 1000 / 203.3 (peak 4.92). Ours, luminance only (the chroma steps of
HDRReference.process keep luminance): youtube-hlg-v2 decode -> x exp2(tone x table) -> sceneRelativeV4 toneExpand with
v6's curve values -> x youtubeOutputLevel. Temporal adaptation and the scene shadow band are the steady state of each
frame (the 16x9 proxy of estimate*TemporalLuminance, 64-bin histogram). Skin protection and area-aware highlights off
(preset settings, as in the study).

Presentation: ours = mapEDRLuminance(out, presentation peak, H). Master, two choices: (a) the same shoulder from its
nominal peak 4.92; (b) the BT.2390 EETF (PQ domain, 1000 nits to H x 203.3 nits, black 0) on luminance. H = 8 is above
both peaks, so it equals unlimited (asserted).

Score: mean |log2(ours / master)| per upload (frames pooled), then mean over uploads, absolute (no level removed: the
level is part of the preset and the squeeze depends on it). Contributions by on-screen band of the master (< 0.25,
0.25-1, > 1) sum to the score. Perceptual cross-check: mean |PQ(ours) - PQ(master)| in 10-bit PQ code values.

Rows:
- Q1 decode (level 1000/203.3, peak 4.92), v6, v8, v9 as played. v9's table was fitted on these 32 uploads and v8's
  trim on Tune of youtube-4k-v2: both are in-sample here, v9 the most.
- Q2 grid over v9's level (x 2^(k/12), k = -8...4, and x 2^(k/48), |k| <= 3) and peak scale (0.15...1); best in-sample and chosen leave one
  upload out (held-out), on every 4th masked pixel (scores of the chosen points are repeated on all pixels in
  'fullPixels'). The criterion for the kill line is the smaller gain over the two master mappings. Control: the
  same grid at unlimited, its choice then played at H.
- Q3 ceiling: a 9^3 (all H) and 17^3 (H = 2 and unlimited) table over SDR R'G'B', fitted leave one upload out to the
  residual of v9 as played, applied on screen (v9 x 2^c, capped at H). Floor: the same refit at unlimited, played
  through the player (presentation peak from a 65^3 code sweep). Held-out throughout. v9 is in-sample, so held-out
  refits lose to it even at unlimited; the comparison that matters is refit at H against the unlimited refit played at H.
- Diagnostic: BT.2390 on our side too (from v9's or a lower declared peak) against master (b), H on its own.

Usage: python3 -I v10_onscreen.py REPO_ROOT [OUTPUT_JSON]
"""
import json
import os
import resource
import sys
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import forward_check as fc  # noqa: E402
import spatial_ceiling as sc  # noqa: E402

WHITE = 203.30556                      # PresetStudy.scoringPaperWhiteNits (calibratedV5.paperWhiteNits)
MASTER_PEAK = 1000.0 / WHITE           # 4.919
HEADROOMS = (1.5, 2.0, 3.0, 8.0)
UNLIMITED = np.inf
# calibratedV6YouTube's curve (v8 and v9 keep it).
PEAK_RATIO = 1121.3187 / 203.30556
HIGHLIGHT, CONTRAST, SHADOW = 0.03439131, 0.29470345, 0.5066481
HEADROOM_V6 = 1.177778
PRESETS = {   # name: (table, tone trim, level, peak scale, curve)
    'decode': (None, 0.0, MASTER_PEAK, None, False),
    'v6': (None, 0.0, 4.263531, 1.0, True),
    'v8': ('grid', 0.9, 4.903061, 1.0, True),
    'v9': ('lut', 0.95, 6.8148537, 0.715, True),
}
# Level ratios to v9's: twelfths of an octave from 2^(-8/12) to 2^(4/12), plus 48ths within 2^(+-3/48) of 1.
LEVEL_RATIOS = tuple(sorted({round(2.0 ** (k / 12), 6) for k in range(-8, 5)} | {round(2.0 ** (k / 48), 6) for k in range(-3, 4)}))
PEAK_SCALES = (0.15, 0.18, 0.21, 0.25, 0.30, 0.35, 0.42, 0.50, 0.60, 0.715, 0.85, 1.0)
BANDS = ((0.0, 0.25), (0.25, 1.0), (1.0, np.inf))
BAND_NAMES = ('<0.25', '0.25-1', '>1')
TARGET_CLIP = 2.0
GRID_STRIDE = 4


def presentation_peak(name, level=None, scale=None):
    table, _, lvl, s, curve = PRESETS[name]
    if not curve:
        return MASTER_PEAK
    return HEADROOM_V6 * (level or lvl) * (scale or s)


# --- pipeline port ---------------------------------------------------------------------------------------------------

def smoothstep(e0, e1, v):
    t = np.clip((v - e0) / max(e1 - e0, 1e-6), 0, 1)
    return t * t * (3 - 2 * t)


def tone_expand(y, adaptation, floor, top):
    """sceneRelativeV4 toneExpand (SDRToHDR.metal, revision 2) with v6's curve values."""
    y = np.clip(y, 0, 1)
    start = 0.68 - 0.20 * CONTRAST
    t = smoothstep(start, 1.0, y)
    shoulder = t * t * (3 - 2 * t)
    strength = min(max(HIGHLIGHT * adaptation, 0), 1)
    floor = min(max(floor, 0.001), 0.20)
    top = min(max(top, floor + 0.025), 0.60)
    transition = smoothstep(floor, top, y)
    low_mid = (PEAK_RATIO - 1) * strength * 0.08 * transition * y
    shoulder_expansion = (PEAK_RATIO - 1) * strength * shoulder * y
    protection = 1 - 0.90 * SHADOW * (1 - transition)
    return np.clip(y + (low_mid + shoulder_expansion) * protection, y, PEAK_RATIO)


def correction(signal, table, record, grid):
    """log2 luminance correction of the decode trim (HDRColorMath.youtubeTrim), per pixel."""
    if table == 'lut':
        flat = signal.reshape(-1, 3)
        index, w = fc._corners(flat, record['knots'])
        return np.einsum('pk,pk->p', w, record['_lum'][index]).reshape(signal.shape[:-1])
    if table == 'grid':
        return trim.apply_grid(grid, trim.code_luma(signal), trim.saturation(signal))
    return np.zeros(signal.shape[:-1])


def linearized(signal, decoded, name, record, grid):
    table, strength, *_ = PRESETS[name]
    return decoded * 2.0 ** (strength * correction(signal, table, record, grid)) if table else decoded


def proxy_state(lin):
    """Steady state of the temporal estimate and scene shadow band for a static frame: the 16x9 proxy of
    estimate*TemporalLuminance, HDRTemporalState.adaptation, the linear64 histogram's percentiles."""
    h, w = lin.shape
    xs = np.minimum((np.arange(16) * w + w // 2) // 16, w - 1)
    ys = np.minimum((np.arange(9) * h + h // 2) // 9, h - 1)
    samples = np.clip(lin[np.ix_(ys, xs)].ravel(), 0, 1)
    average = min(max(float(samples.mean()), 0.001), 1)
    adaptation = min(max(0.94 + 0.12 * (0.5 - average), 0.90), 1.06)
    bins = np.bincount(np.minimum((np.clip(samples, 0, 0.999999) * 64).astype(int), 63), minlength=64)
    cumulative = np.cumsum(bins)

    def quantile(fraction):
        target = max(1, int(bins.sum() * fraction))
        return (int(np.argmax(cumulative >= target)) + 0.5) / 64
    p05, p10, p25 = quantile(0.05), quantile(0.10), quantile(0.25)
    floor = min(max(p05, 0.001), 0.20)
    top = min(max(p10 + 0.5 * (p25 - p10), floor + 0.025), 0.60)
    return adaptation, floor, top


def output_units(signal, name, record, grid, adaptation=None, floor=0.01, top=0.1125):
    """Our output before the level for codes `signal` (curve units), at a fixed state (default TA 1, neutral band)."""
    decoded = trim.decode_v2(signal) @ trim.L709
    lin = linearized(signal, decoded, name, record, grid)
    if not PRESETS[name][4]:
        return lin
    return tone_expand(lin, 1.0 if adaptation is None else adaptation, floor, top)


# --- presentation ----------------------------------------------------------------------------------------------------

def map_edr(y, mastering, display):
    """mapEDRLuminance (Presentation.metal / EDRDisplayMapper.mapLuminance)."""
    y = np.maximum(y, 0)
    mastering = max(mastering, 1.0)
    display = min(max(display, 1.0), mastering)
    if display <= 1.0:
        return np.minimum(y, 1.0)
    bounded = np.minimum(y, mastering)
    if display >= mastering - 1e-6:
        return bounded
    curvature = 1 / (display - 1) - 1 / (mastering - 1)
    x = bounded - 1
    mapped = np.minimum(1 + x / np.maximum(1 + curvature * x, 1e-6), display)
    return np.where(y <= 1, y, mapped).astype(y.dtype)


M1, M2, C1, C2, C3 = 0.1593017578125, 78.84375, 0.8359375, 18.8515625, 18.6875


def pq(nits):
    nits = np.asarray(nits)
    y = np.clip(nits / np.asarray(10000, nits.dtype if nits.dtype == np.float32 else np.float64), 0, 1) ** M1
    return ((C1 + C2 * y) / (1 + C3 * y)) ** M2


def pq_inverse(e):
    p = np.clip(e, 0, 1) ** (1 / M2)
    return 10000 * (np.maximum(p - C1, 0) / (C2 - C3 * p)) ** (1 / M1)


def eetf(relative, display, source_peak=MASTER_PEAK):
    """BT.2390 EETF on luminance: source 0...source_peak (default the master's 1000 nits), target 0...display, both
    relative to 203.3 nits; black 0. Above the source peak the value is clipped to the display."""
    target = display * WHITE
    if not np.isfinite(display) or display >= source_peak:
        return np.minimum(relative, source_peak) if np.isfinite(display) else relative
    source_max = pq(source_peak * WHITE)
    e1 = pq(np.minimum(relative, source_peak) * WHITE) / source_max
    max_lum = pq(target) / source_max
    ks = 1.5 * max_lum - 0.5
    t = (e1 - ks) / (1 - ks)
    spline = ((2 * t ** 3 - 3 * t ** 2 + 1) * ks + (t ** 3 - 2 * t ** 2 + t) * (1 - ks)
              + (-2 * t ** 3 + 3 * t ** 2) * max_lum)
    e2 = np.where(e1 < ks, e1, spline)
    return (pq_inverse(e2 * source_max) / WHITE).astype(relative.dtype)


def master_on_screen(master, mapping, display):
    if not np.isfinite(display):
        return master
    return map_edr(master, MASTER_PEAK, display) if mapping == 'a' else eetf(master, display)


def ours_on_screen(out, peak, display):
    return map_edr(out, peak, 1e9 if not np.isfinite(display) else display)


# --- data ------------------------------------------------------------------------------------------------------------

def load(root, record, grid):
    """Masked per-pixel float32 columns of every Tune upload, frames pooled, plus per-upload offsets."""
    manifest = json.load(open(f'{root}/data_video/youtube-4k-v3/manifest.json'))
    uploads = sorted({p['video'] for p in manifest['pairs'] if p['split'] == 'tune'})
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    columns = {k: [] for k in ('rgb', 'decode', 'master', 'u_v6', 'u_v8', 'u_v9', 'u_v9_lo', 'u_v9_hi', 'sc_v9')}
    counts, missing, states, videos, area = [], [], [], [], []
    knee = 0.68 - 0.20 * CONTRAST
    knee += 0.25 * (1 - knee)                           # HDRReference.highlightAreaKnee
    for video in uploads:
        n0 = sum(len(c) for c in columns['decode'])
        for index in range(len(trim.FRACTIONS)):
            paths = [f'{cache}/{video}_{role}_{index}.npy' for role in ('sdr', 'hdr')]
            if not all(os.path.exists(p) for p in paths):
                continue
            sdr, hdr = (np.load(p).astype(np.float64) / 65535 for p in paths)
            if np.corrcoef((sdr @ trim.L709).ravel(), (hdr @ trim.L2020).ravel())[0, 1] < 0.9:
                continue
            maps = sc.frame_maps(sdr, hdr, record)
            m = maps['mask']
            decoded = trim.decode_v2(sdr) @ trim.L709
            master = (trim.master(hdr) @ trim.L2020) * MASTER_PEAK
            columns['rgb'].append(np.round(sdr[m] * 65535).astype(np.uint16))
            columns['decode'].append(decoded[m].astype(np.float32))
            columns['master'].append(master[m].astype(np.float32))
            columns['sc_v9'].append(maps['v9'][m].astype(np.float32))
            for name in ('v6', 'v8', 'v9'):
                lin = linearized(sdr, decoded, name, record, grid)
                state = proxy_state(lin)
                columns[f'u_{name}'].append(tone_expand(lin[m], *state).astype(np.float32))
                states.append((name, *state))
                if name == 'v9':
                    columns['u_v9_lo'].append(tone_expand(lin[m], 0.90, *state[1:]).astype(np.float32))
                    columns['u_v9_hi'].append(tone_expand(lin[m], 1.06, *state[1:]).astype(np.float32))
                    area.append(float((lin[m] > knee).mean()))
        n = sum(len(c) for c in columns['decode']) - n0
        if n:
            counts.append(n)
            videos.append(video)
        else:
            missing.append(video)
    if missing:
        raise SystemExit(f'trim-fit frame cache missing for {missing}; not decoding without asking')
    data = {k: np.concatenate(v) for k, v in columns.items()}
    del columns
    counts = np.array(counts)
    starts = np.concatenate([[0], np.cumsum(counts)[:-1]])
    st = {name: np.array([s[1:] for s in states if s[0] == name]) for name in ('v6', 'v8', 'v9')}
    state_summary = {name: {'adaptation': [float(a.min()), float(np.median(a)), float(a.max())],
                            'shadowFloorMedian': float(np.median(s[:, 1])), 'shadowTopMedian': float(np.median(s[:, 2]))}
                     for name, s in st.items() for a in [s[:, 0]]}
    state_summary['v9AboveAreaKneeShare'] = float(np.mean(area))
    return data, videos, starts, counts, state_summary


class Scorer:
    def __init__(self, starts, counts):
        self.starts, self.counts = starts, counts

    def per_upload(self, values):
        return np.add.reduceat(values.astype(np.float64), self.starts) / self.counts

    def log(self, ours, reference):
        return self.per_upload(np.abs(np.log2(np.maximum(ours, 1e-9)) - np.log2(reference)))

    def pq(self, ours, reference):
        return self.per_upload(np.abs(pq(ours * WHITE) - pq(reference * WHITE)) * 1023)

    def bands(self, ours, reference):
        e = np.abs(np.log2(np.maximum(ours, 1e-9)) - np.log2(reference))
        out = {}
        for (lo, hi), name in zip(BANDS, BAND_NAMES):
            inside = (reference >= lo) & (reference < hi)
            out[name] = {'contribution': float(np.mean(self.per_upload(np.where(inside, e, 0)))),
                         'pixelShare': float(np.mean(self.per_upload(inside.astype(np.float32))))}
        return out


def displays():
    """(key, H, mapping): unlimited, then each H under (a) and (b)."""
    return [('unlimited', UNLIMITED, None)] + [(f'H{h:g}/{m}', h, m) for h in HEADROOMS for m in ('a', 'b')]


# --- Q3 tables -------------------------------------------------------------------------------------------------------

def louo_tables(rgb, target, starts, counts, n, callback):
    """Leave-one-upload-out n^3 tables of `target` over SDR R'G'B'; callback(upload, table). Per-upload normal
    equations are recomputed and subtracted in place, never stored (17^3 is 193 MB each)."""
    k = n ** 3
    ends = starts + counts
    total_a, total_b = np.zeros((k, k)), np.zeros((k, 1))
    for s, e in zip(starts, ends):
        a, b = fc.equations(rgb[s:e], target[s:e, None], n)
        total_a += a
        total_b += b
        del a
    total_a += fc._penalty(n)
    fc._penalties.clear()
    for u, (s, e) in enumerate(zip(starts, ends)):
        a, b = fc.equations(rgb[s:e], target[s:e, None], n)
        np.subtract(total_a, a, out=a)
        callback(u, (n, np.linalg.solve(a, total_b - b)))
        del a


def main():
    root = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/v10-onscreen-v1.json'
    began = time.time()
    record = json.load(open(f'{root}/dataset/analysis/youtube-hlg-lut-v1.json'))
    record['_lum'] = np.asarray(record['luminance'], float)
    grid = np.asarray(json.load(open(f'{root}/dataset/analysis/youtube-hlg-trim-v1.json'))['luminanceGrid'], float)
    result = {'version': 'v10-onscreen-v1', 'split': 'tune', 'manifest': 'data_video/youtube-4k-v3/manifest.json',
              'units': 'mean |log2 on-screen luminance| per upload, then mean over uploads; 1.0 = 203.3 nits',
              'headrooms': list(HEADROOMS)}

    # Fidelity: fixed codes at temporal adaptation 1, neutral band.
    codes = np.array([[1, 1, 1], [1, 1, 0.875], [1, 1, 0.94]], float)
    fidelity = {name: {'(' + ', '.join(f'{x:g}' for x in c) + ')': float(v) for c, v in zip(codes, output_units(codes, name, record, grid) * PRESETS[name][2])}
                for name in ('v6', 'v8', 'v9')}
    steps = np.linspace(0, 1, 65)
    sweep = np.stack(np.meshgrid(steps, steps, steps, indexing='ij'), -1).reshape(-1, 3)
    v9_sweep = output_units(sweep, 'v9', record, grid) * PRESETS['v9'][2]
    fidelity['v9 sweep 65^3'] = {'max': float(v9_sweep.max()), 'at': [float(v) for v in sweep[v9_sweep.argmax()]]}
    fidelity['presentationPeak'] = {name: presentation_peak(name) for name in PRESETS}
    print('fidelity:', json.dumps(fidelity), flush=True)
    result['fidelity'] = dict(fidelity, note='TA 1, neutral shadow band; report: v9 white 4.88, (1,1,0.875) 5.63-5.73, '
                                             '(1,1,0.94) 5.18; v8 white 5.73')
    del v9_sweep

    data, videos, starts, counts, states = load(root, record, grid)
    S = Scorer(starts, counts)
    print(f'{len(videos)} Tune uploads, {counts.sum()} masked pixels, '
          f'{resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2**30:.2f} GB peak, {time.time() - began:.0f} s',
          flush=True)
    result['uploads'] = len(videos)
    result['steadyState'] = states
    master = data['master']
    outputs = {'decode': data['decode'] * np.float32(MASTER_PEAK)}
    for name in ('v6', 'v8', 'v9'):
        outputs[name] = data[f'u_{name}'] * np.float32(PRESETS[name][2])

    # Ladder to the known 0.0891 (unlimited, v9).
    level9 = PRESETS['v9'][2]
    sc_v9 = data['sc_v9']
    ladder = {'spatial_ceiling v9 (no curve, pooled level removed)': float(np.mean(S.per_upload(np.abs(sc_v9 - np.median(sc_v9)))))}
    lin9 = (master / np.float32(MASTER_PEAK)) / 2.0 ** sc_v9.astype(np.float64)   # decode x 2^(0.95 L) (no curve)
    ladder['no curve, absolute level 6.81'] = float(np.mean(S.log(lin9 * level9, master)))
    ladder['curve (steady state), absolute level 6.81 = v9 as played unlimited'] = float(np.mean(S.log(outputs['v9'], master)))
    r = np.log2(master) - np.log2(outputs['v9'])
    ladder['curve, pooled level removed'] = float(np.mean(S.per_upload(np.abs(r - np.median(r)))))
    ladder['curve TA 0.90, absolute'] = float(np.mean(S.log(data['u_v9_lo'] * level9, master)))
    ladder['curve TA 1.06, absolute'] = float(np.mean(S.log(data['u_v9_hi'] * level9, master)))
    ta_bound = {}
    for key, h, mapping in displays():
        if key in ('unlimited', 'H2/a', 'H2/b'):
            ref = master_on_screen(master, mapping, h)
            ta_bound[key] = {f'TA {ta}': float(np.mean(S.log(ours_on_screen(data[col] * level9, presentation_peak('v9'), h), ref)))
                             for ta, col in ((0.90, 'u_v9_lo'), (1.06, 'u_v9_hi'))}
    ladder['taBound'] = ta_bound
    del lin9, r, data['u_v9_lo'], data['u_v9_hi'], data['sc_v9'], sc_v9
    result['ladder'] = ladder
    print('ladder:', json.dumps(ladder, indent=1), flush=True)

    # Q1 and Q4: presets as played.
    q1, per_upload_rows = {}, {}
    refs = {}
    for key, h, mapping in displays():
        ref = master_on_screen(master, mapping, h)
        row = {}
        for name in PRESETS:
            ours = ours_on_screen(outputs[name], presentation_peak(name), h)
            scores = S.log(ours, ref)
            per_upload_rows[f'{key}/{name}'] = [round(float(v), 5) for v in scores]
            row[name] = {'log2': float(scores.mean()), 'pq': float(S.pq(ours, ref).mean()), 'bands': S.bands(ours, ref)}
        q1[key] = row
        if key in ('unlimited', 'H8/a', 'H8/b'):
            refs[key] = row
        print(f'{key:10s} ' + '  '.join(f'{n} {row[n]["log2"]:.4f}/{row[n]["pq"]:.2f}' for n in PRESETS), flush=True)
    for name in PRESETS:
        for m in ('a', 'b'):
            assert abs(q1[f'H8/{m}'][name]['log2'] - q1['unlimited'][name]['log2']) < 1e-6, (name, m)
    result['q1'] = q1

    # Q2: grid over v9's level and peak scale.
    levels = [level9 * r for r in LEVEL_RATIOS]
    keys = [k for k, _, _ in displays()]
    # The grid reads every GRID_STRIDE-th masked pixel (per upload); its own v9 row is scored on the same pixels.
    take = np.arange(len(master)) % GRID_STRIDE == 0
    sub_counts = np.add.reduceat(take.astype(np.int64), starts)
    G = Scorer(np.concatenate([[0], np.cumsum(sub_counts)[:-1]]), sub_counts)
    sub_master, sub_u9 = master[take], data['u_v9'][take]
    grid_log = np.zeros((len(keys), len(levels), len(PEAK_SCALES), len(videos)))
    grid_pq = np.zeros_like(grid_log)
    for di, (key, h, mapping) in enumerate(displays()):
        ref = master_on_screen(sub_master, mapping, h)
        for li, level in enumerate(levels):
            out = sub_u9 * np.float32(level)
            for si, scale in enumerate(PEAK_SCALES):
                ours = ours_on_screen(out, HEADROOM_V6 * level * scale, h)
                grid_log[di, li, si] = G.log(ours, ref)
                if key in ('unlimited', 'H2/a', 'H2/b'):
                    grid_pq[di, li, si] = G.pq(ours, ref)
        print(f'  grid {key} done, {time.time() - began:.0f} s', flush=True)
    i0, j0 = LEVEL_RATIOS.index(1.0), PEAK_SCALES.index(0.715)

    def choose(score_cube, train):
        """argmin over (level, scale) of the mean over `train` uploads; score_cube (levels, scales, uploads)."""
        mean = score_cube[:, :, train].mean(-1)
        return np.unravel_index(int(np.argmin(mean)), mean.shape)

    def joint(di_pair, train):
        """argmin of the larger ratio to v9-as-played over two displays (the kill line's 'both mappings')."""
        ratios = [grid_log[d][:, :, train].mean(-1) / grid_log[d][i0, j0, train].mean() for d in di_pair]
        worst = np.maximum(*ratios)
        return np.unravel_index(int(np.argmin(worst)), worst.shape)

    def describe(li, si):
        peak = HEADROOM_V6 * levels[li] * PEAK_SCALES[si]
        return {'level': round(levels[li], 4), 'levelRatio': LEVEL_RATIOS[li], 'peakScale': PEAK_SCALES[si],
                'presentationPeak': round(peak, 3),
                # what a declared peak below the real one flattens (v9 output above it, every masked pixel)
                'shareAbovePeak': float(np.mean(S.per_upload((data['u_v9'] * np.float32(levels[li]) > peak).astype(np.float32))))}

    def full(key, li, si):
        """Mean log2 score of a grid point on every masked pixel."""
        _, h, mapping = next(d for d in displays() if d[0] == key)
        return float(S.log(ours_on_screen(data['u_v9'] * np.float32(levels[li]), HEADROOM_V6 * levels[li] * PEAK_SCALES[si], h),
                           master_on_screen(master, mapping, h)).mean())

    all_uploads = np.arange(len(videos))
    q2 = {}
    unl = keys.index('unlimited')
    for di, key in enumerate(keys):
        cube = grid_log[di]
        base = cube[i0, j0]
        li, si = choose(cube, all_uploads)
        held = np.array([cube[(*choose(cube, all_uploads[all_uploads != u]), u)] for u in all_uploads])
        # Control: the choice made at unlimited, played here (held out the same way).
        held_control = np.array([cube[(*choose(grid_log[unl], all_uploads[all_uploads != u]), u)] for u in all_uploads])
        q2[key] = {'v9': float(base.mean()),
                   'bestInSample': dict(describe(li, si), score=float(cube[li, si].mean()),
                                        gain=float(1 - cube[li, si].mean() / base.mean()),
                                        gainFullPixels=float(1 - full(key, li, si) / full(key, i0, j0))),
                   'heldOut': {'score': float(held.mean()), 'gain': float(1 - held.mean() / base.mean()),
                               'uploadsImproved': int((held < base - 1e-12).sum())},
                   'unlimitedChoiceHeldOut': {'score': float(held_control.mean()),
                                              'gain': float(1 - held_control.mean() / base.mean())},
                   'levelOnly (scale 0.715)': {'bestLevelRatio': LEVEL_RATIOS[int(np.argmin(cube[:, j0].mean(-1)))],
                                               'score': float(cube[:, j0].mean(-1).min())},
                   'peakOnly (level 6.81)': {'bestPeakScale': PEAK_SCALES[int(np.argmin(cube[i0].mean(-1)))],
                                             'score': float(cube[i0].mean(-1).min())}}
        if key in ('unlimited', 'H2/a', 'H2/b'):
            pq_cube = grid_pq[di]
            pli, psi = choose(pq_cube, all_uploads)
            q2[key]['pq'] = {'v9': float(pq_cube[i0, j0].mean()),
                             'bestInSample': dict(describe(pli, psi), score=float(pq_cube[pli, psi].mean())),
                             'logBestUnderPQ': float(pq_cube[li, si].mean())}
    for h in HEADROOMS:
        pair = (keys.index(f'H{h:g}/a'), keys.index(f'H{h:g}/b'))
        li, si = joint(pair, all_uploads)
        held = {m: [] for m in ('a', 'b')}
        for u in all_uploads:
            lj, sj = joint(pair, all_uploads[all_uploads != u])
            for m, d in zip(('a', 'b'), pair):
                held[m].append(grid_log[d][lj, sj, u])
        q2[f'H{h:g} joint'] = dict(describe(li, si), **{
            f'gainInSample/{m}': float(1 - grid_log[d][li, si].mean() / grid_log[d][i0, j0].mean()) for m, d in zip('ab', pair)},
            **{f'gainHeldOut/{m}': float(1 - np.mean(held[m]) / grid_log[d][i0, j0].mean()) for m, d in zip('ab', pair)},
            **{f'uploadsImprovedHeldOut/{m}': int(sum(v < grid_log[d][i0, j0, u] - 1e-12 for u, v in enumerate(held[m])))
               for m, d in zip('ab', pair)},
            **{f'gainInSampleFullPixels/{m}': float(1 - full(keys[d], li, si) / full(keys[d], i0, j0))
               for m, d in zip('ab', pair)})
    result['q2'] = q2
    result['q2Grid'] = {'levelRatios': list(LEVEL_RATIOS), 'peakScales': list(PEAK_SCALES),
                        'meanLog2': {key: np.round(grid_log[d].mean(-1), 5).tolist() for d, key in enumerate(keys)}}
    print(json.dumps({k: v for k, v in q2.items()}, indent=1), flush=True)

    # Diagnostic for the choice of master mapping: BT.2390 on our side too (from v9's presentation peak, or a lower
    # declared one), scored against master (b). If the peak knob stops helping, the (b) gain belongs to the player's
    # shoulder, not to the preset.
    same_curve = {}
    for h in HEADROOMS:
        ref = master_on_screen(sub_master, 'b', h)
        out = sub_u9 * np.float32(level9)
        row = {f'{s:g}': float(G.log(eetf(out, h, HEADROOM_V6 * level9 * s), ref).mean()) for s in PEAK_SCALES}
        row['shoulder at 0.715 (as played)'] = float(grid_log[keys.index(f'H{h:g}/b'), i0, j0].mean())
        same_curve[f'H{h:g}/b'] = row
    result['diagnosticBT2390BothSides'] = same_curve
    print('BT.2390 on both sides:', json.dumps(same_curve), flush=True)
    del sub_master, sub_u9, take

    # Q3: static pointwise ceilings, held out.
    for name in ('decode', 'v6', 'v8'):
        del outputs[name]
    for column in ('u_v6', 'u_v8', 'decode'):
        del data[column]
    rgb = data['rgb'].astype(np.float32) / np.float32(65535)
    del data['rgb']
    v9_peak = presentation_peak('v9')
    sweep_v9 = output_units(sweep, 'v9', record, grid) * level9
    q3 = {}

    def run_table(n, fit_key, eval_keys):
        """Fit at fit_key (residual of v9 as played there), score at eval_keys (on screen, capped at H)."""
        _, h_fit, m_fit = next(d for d in displays() if d[0] == fit_key)
        ref_fit = master_on_screen(master, m_fit, h_fit)
        played = ours_on_screen(outputs['v9'], v9_peak, h_fit)
        target = np.clip(np.log2(ref_fit) - np.log2(played), -TARGET_CLIP, TARGET_CLIP).astype(np.float64)
        del ref_fit
        held = np.zeros(len(master), np.float32)
        peaks = []

        def store(u, table):
            s, e = starts[u], starts[u] + counts[u]
            held[s:e] = fc.apply_lut(table, rgb[s:e])[:, 0]
            if fit_key == 'unlimited':     # the refit's own presentation peak, from the code sweep
                peaks.append(float((sweep_v9 * 2.0 ** fc.apply_lut(table, sweep)[:, 0]).max()))
        louo_tables(rgb, target, starts, counts, n, store)
        del target
        rows = {}
        for key in eval_keys:
            _, h, m = next(d for d in displays() if d[0] == key)
            ref = master_on_screen(master, m, h)
            if fit_key == 'unlimited':     # refit becomes part of the preset, played through the player
                corrected = np.empty_like(master)
                for u in range(len(videos)):
                    s, e = starts[u], starts[u] + counts[u]
                    corrected[s:e] = ours_on_screen(outputs['v9'][s:e] * 2.0 ** held[s:e], peaks[u], h)
            else:                          # display-domain correction, capped at H
                corrected = np.minimum(played * 2.0 ** held, h if np.isfinite(h) else np.inf)
            rows[key] = {'log2': float(S.log(corrected, ref).mean()), 'pq': float(S.pq(corrected, ref).mean()),
                         'v9': q1[key]['v9']['log2'], 'v9pq': q1[key]['v9']['pq'], 'bands': S.bands(corrected, ref)}
            rows[key]['gain'] = 1 - rows[key]['log2'] / rows[key]['v9']
        if peaks:
            rows['presentationPeak'] = [float(np.min(peaks)), float(np.median(peaks)), float(np.max(peaks))]
        return rows

    display_keys = [k for k in keys if k != 'unlimited']
    q3['9^3 unlimited refit, played'] = run_table(9, 'unlimited', ['unlimited'] + display_keys)
    print('  9^3 unlimited done', time.time() - began, flush=True)
    for key in display_keys:
        q3[f'9^3 fitted at {key}'] = run_table(9, key, [key])
    print('  9^3 per display done', time.time() - began, flush=True)
    q3['17^3 unlimited refit, played'] = run_table(17, 'unlimited', ['unlimited', 'H2/a', 'H2/b'])
    print('  17^3 unlimited done', time.time() - began, flush=True)
    for key in ('H2/a', 'H2/b'):
        q3[f'17^3 fitted at {key}'] = run_table(17, key, [key])
    result['q3'] = q3
    result['perUpload'] = per_upload_rows
    result['videos'] = videos
    for name, rows in q3.items():
        print(name, {k: (round(v['log2'], 4), round(v['gain'], 3)) for k, v in rows.items() if isinstance(v, dict)})
    json.dump(result, open(output, 'w'), indent=1, default=float)
    print('peak RSS GB', round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2**30, 2), 'seconds', round(time.time() - began))


if __name__ == '__main__':
    main()
