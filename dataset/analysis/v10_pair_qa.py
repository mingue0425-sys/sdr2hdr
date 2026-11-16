"""v10 follow-up B: a pair-quality check that could be fixed before any data is scored. (Tune only, cached frames
only; nothing is decoded, probed or opened except the trim fit's cached .npy frames and existing results/ JSON.)

Question. v10_table_refit.py Part 1 found by accident that the Tune pair Qqzzn4q-MXg is a faulty pair: predicting its
SDR rendition from its HDR rendition with YouTube's HLG->SDR conversion fitted on the other 31 uploads leaves an RMS
of 11.3 8-bit levels (bias about -7), against median 4.3 and maximum 8.6 for the others. Can that diagnosis become a
rule written down in advance and applied to every pair of every split before the pair is used: "predict the SDR
rendition from the HDR rendition with the pooled HLG->SDR transform; reject the pair if the residual is beyond a
threshold"? Which statistic separates best, with what margins, how stable is it over an upload's frames, and what does
it cost at dataset-build time?

Frames: the trim fit's cache (.build/tmp/youtube-trim-fit/), 9 frames per Tune upload of youtube-4k-v3 at 10%...90%
of the duration, both renditions, 256x144 R'G'B' (16-bit, area-downscaled from 4K, limited->full range). A pair whose
luma planes correlate below 0.9 is dropped (none in Tune).

Transform (as v10_table_refit Part 1): three 17^3 trilinear tables HLG R'G'B' -> SDR R'G'B', 64^3 cell aggregation
of all pixels, each upload total weight 1e5, ridge 1, smoothing 10, stencil CG. Held out, two versions:
- louoAll: for each upload, fitted on the other 31 (faulty pair included: a rule written in advance does not know it);
- louoSound: fitted on the other uploads without Qqzzn4q-MXg (closer to a transform frozen from vetted Tune pairs;
  for the faulty pair itself it equals louoAll).
Residual d = (prediction - SDR) x 255, in 8-bit SDR code levels, per channel.

Statistics (list fixed before the full-data results were computed; but the RMS and bias were already known from the
refit record, and the dark-band statistics were built from that record's black-end evidence on this same faulty pair,
so none of them is blind to it):
- rms: sqrt(mean d^2) over the standard sample (pixels with largest channel in 0.02...0.99 in both renditions, every
  2nd such pixel pooled per upload: reproduces 11.3 / 4.3 / 8.6);
- bias: mean d over the sample and the three channels (signed; the rule uses |bias|);
- robustRms: 1.4826 x median |d| over the sample (keeps the bias, discounts tails);
- share8: share of sample pixels whose largest |d| over channels exceeds 8 levels;
- darkBias: mean d over pixels with HDR code luma (BT.2020 weights) below 0.15, no clipping filter (the black end the
  sample drops), pixels black in both renditions excluded (letterbox);
- asymmetry: darkBias - mean d over sample pixels with HDR code luma >= 0.15;
- sdrLiftWhereHdrBlack: median over inner pixels (6 rows off each edge) whose HDR channels are all 0 of the SDR
  largest channel, in levels (no transform; Part 1's 'black-end' observation). Undefined when < 20 such pixels.
Per frame and per upload (pixels pooled over the upload's frames).

Rows
- reproduction: per-upload rms/bias under louoAll against v10-table-refit-v1.json part1.forwardLOUO.
- separation (per upload, both transforms): the faulty value F, the sound uploads' median and worst W (largest |.|),
  F/W, and robust z (median/MAD of the sound uploads) of F and W. Per frame: the faulty pair's weakest frame
  against the strongest of the 279 sound frames.
- stability: per upload, the SD and range of the per-frame statistic; within-upload SD against between-upload SD.
- fewer frames: for k = 1, 2, 3 frames, every k-subset of an upload's frames pooled (sum-decomposable statistics:
  rms, bias, share8, darkBias): the faulty pair's weakest subset against the sound uploads' strongest.
- resolution: the same per-upload statistics with both renditions further area-averaged (in code values) to 128x72
  and 64x36, transform unchanged.
- proposal (rule fixed here, before the numbers): the statistic with the largest F/W under louoAll at the upload level
  that is defined on every sound upload and also separates per frame (statistics defined on only some
  uploads are reported, not proposed; this condition was added after a 4-upload timing run, before the full run);
  threshold at the geometric midpoint sqrt(F W), rounded; margins T/W and F/T. With a
  single faulty example the threshold is in-sample and nothing can be said about the miss rate.
- records (results/ JSON only; no Validation or Test media is read): per study (youtube-4k-v2, youtube-4k-v3,
  youtube-lut-v1), split and row (selected candidate on Tune and Validation; Test rows candidate-youtube,
  v6/v7/v8-youtube), per-window objective / median window and per-upload mean / median upload. Uploads at >= 2.5x
  the median upload in some row, or with a window >= 3.5x the median window, are listed as CANDIDATES BY SCORE ONLY
  (not diagnosed). Calibration on Tune: the Spearman rank correlation between an upload's Tune loss ratio and its
  forward statistic, and the faulty pair's rank by loss. The records' excludedPairs are listed.

darkPixels (per frame and upload) is the number of pixels in the dark band: a frame can have none (15 Tune frames).

Usage: python3 -I v10_pair_qa.py REPO_ROOT [OUTPUT_JSON]
(V10_QA_LIMIT=N in the environment restricts to N uploads for a timing run; not for results.) NaN is written as null.
"""
import itertools
import json
import os
import sys
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import v10_table_refit as tr  # noqa: E402

OUTLIER = tr.OUTLIER
SAMPLE_LO, SAMPLE_HI = 0.02, 0.99
DARK = 0.15
TOL = 8.0
INNER = 6
MIN_BLACK = 20
STATS = ('rms', 'bias', 'robustRms', 'share8', 'darkBias', 'asymmetry', 'sdrLiftWhereHdrBlack')
SUMMABLE = ('rms', 'bias', 'share8', 'darkBias')
SIGNED = ('bias', 'darkBias', 'asymmetry')
FACTORS = (1, 2, 4)
SUBSETS = (1, 2, 3)
UPLOAD_FLAG, WINDOW_FLAG = 2.5, 3.5
STUDIES = ('youtube-4k-v2', 'youtube-4k-v3', 'youtube-lut-v1')
TEST_ROWS = ('candidate-youtube', 'v6-youtube', 'v7-youtube', 'v8-youtube')


def load(root, videos, grid):
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    frames, forward, corr = {}, {}, {}
    for v in videos:
        kept, corr[v] = [], []
        for index in range(len(trim.FRACTIONS)):
            paths = [f'{cache}/{v}_{role}_{index}.npy' for role in ('sdr', 'hdr')]
            if not all(os.path.exists(p) for p in paths):
                raise SystemExit(f'trim-fit frame cache missing for {v} frame {index}; stopping (no decoding)')
            sdr, hdr = (np.load(p).astype(np.float64) / 65535 for p in paths)
            r = float(np.corrcoef((sdr @ trim.L709).ravel(), (hdr @ trim.L2020).ravel())[0, 1])
            corr[v].append(round(r, 4))
            if r >= 0.9:
                kept.append((index, sdr, hdr))
        f = tr.forward_bins(kept, grid)
        forward[v] = {'stencil': f['stencil'], 'rhs': f['rhs']}
        frames[v] = [(i, s.astype(np.float32), h.astype(np.float32)) for i, s, h in kept]
        del kept, f
    return frames, forward, corr


def transforms(grid, forward, videos, exclude):
    total_s = sum(forward[v]['stencil'] for v in videos)
    total_r = sum(forward[v]['rhs'] for v in videos)
    out, x0 = {}, [None, None, None]
    for v in videos:
        s, r = total_s - forward[v]['stencil'], total_r - forward[v]['rhs']
        if exclude and v != exclude:
            s, r = s - forward[exclude]['stencil'], r - forward[exclude]['rhs']
        tables = [tr.solve(grid, s, r[:, c], x0=x0[c]) for c in range(3)]
        x0 = tables
        out[v] = tables
    return out


def area(a, factor):
    if factor == 1:
        return a
    h, w = a.shape[:2]
    return a.reshape(h // factor, factor, w // factor, factor, 3).mean((1, 3))


def frame_parts(sdr, hdr, tables, factor, stride_mask=None):
    """Per-frame sufficient pieces. stride_mask: which sample pixels to keep (pooled every-2nd rule)."""
    s, h = area(sdr.astype(np.float64), factor), area(hdr.astype(np.float64), factor)
    d = (tr.forward_apply(tables, h.reshape(-1, 3)) - s.reshape(-1, 3)) * 255
    sm, hm = s.reshape(-1, 3).max(-1), h.reshape(-1, 3).max(-1)
    sample = (sm > SAMPLE_LO) & (hm > SAMPLE_LO) & (sm < SAMPLE_HI) & (hm < SAMPLE_HI)
    if stride_mask is not None:
        sample = stride_mask
    hl = h.reshape(-1, 3) @ trim.L2020
    dark = (hl < DARK) & ~((sm == 0) & (hm == 0))
    bright = sample & (hl >= DARK)
    ds = d[sample]
    inner_h, inner_s = h[INNER:-INNER].reshape(-1, 3), s[INNER:-INNER].reshape(-1, 3)
    black = inner_h.max(-1) == 0
    return {'n': int(sample.sum()), 'sum': float(ds.sum()), 'sq': float((ds ** 2).sum()),
            'over': int((np.abs(ds).max(-1) > TOL).sum()), 'absd': np.abs(ds).ravel(),
            'chan': ds.sum(0), 'darkN': int(dark.sum()), 'darkSum': float(d[dark].sum()),
            'brightN': int(bright.sum()), 'brightSum': float(d[bright].sum()),
            'lift': inner_s[black].max(-1) * 255 if black.sum() else np.zeros(0)}


def combine(parts):
    n = sum(p['n'] for p in parts)
    dn, bn = sum(p['darkN'] for p in parts), sum(p['brightN'] for p in parts)
    dark = sum(p['darkSum'] for p in parts) / (3 * dn) if dn else np.nan
    bright = sum(p['brightSum'] for p in parts) / (3 * bn) if bn else np.nan
    lift = np.concatenate([p['lift'] for p in parts])
    absd = np.concatenate([p['absd'] for p in parts]) if parts[0]['absd'] is not None else None
    return {'rms': float(np.sqrt(sum(p['sq'] for p in parts) / (3 * n))),
            'bias': float(sum(p['sum'] for p in parts) / (3 * n)),
            'robustRms': float(1.4826 * np.median(absd)) if absd is not None else np.nan,
            'share8': float(sum(p['over'] for p in parts) / n),
            'darkBias': float(dark), 'asymmetry': float(dark - bright),
            'sdrLiftWhereHdrBlack': float(np.median(lift)) if lift.size >= MIN_BLACK else np.nan,
            'darkPixels': int(dn), 'biasPerChannel': (sum(p['chan'] for p in parts) / n).round(2).tolist()}


def upload_parts(frames, tables, factor):
    """Per-frame parts; at factor 1 the sample is the pooled every-2nd pixel of the clipping-filtered sample."""
    masks = None
    if factor == 1:
        keeps = []
        for _, s, h in frames:
            sm, hm = s.reshape(-1, 3).max(-1), h.reshape(-1, 3).max(-1)
            keeps.append((sm > SAMPLE_LO) & (hm > SAMPLE_LO) & (sm < SAMPLE_HI) & (hm < SAMPLE_HI))
        pooled = np.concatenate(keeps)
        chosen = np.zeros_like(pooled)
        chosen[np.flatnonzero(pooled)[::2]] = True
        sizes = np.cumsum([0] + [k.size for k in keeps])
        masks = [chosen[a:b] for a, b in zip(sizes[:-1], sizes[1:])]
    return [frame_parts(s, h, tables, factor, None if masks is None else masks[k])
            for k, (_, s, h) in enumerate(frames)]


def magnitude(stat, value):
    return abs(value) if stat in SIGNED else value


def separation(per_upload, per_frame, sound):
    out = {}
    for stat in STATS:
        f = magnitude(stat, per_upload[OUTLIER][stat])
        vals = np.array([magnitude(stat, per_upload[v][stat]) for v in sound])
        vals = vals[~np.isnan(vals)]
        if np.isnan(f) or not len(vals):
            out[stat] = {'faulty': None if np.isnan(f) else f, 'soundDefined': int(len(vals))}
            continue
        med = float(np.median(vals))
        mad = float(1.4826 * np.median(np.abs(vals - med)))
        w = float(vals.max())
        ff = np.array([magnitude(stat, x[stat]) for x in per_frame[OUTLIER]])
        sf = np.array([magnitude(stat, x[stat]) for v in sound for x in per_frame[v]])
        ff, sf = ff[~np.isnan(ff)], sf[~np.isnan(sf)]
        out[stat] = {'faulty': f, 'soundMedian': med, 'soundWorst': w,
                     'soundWorstUpload': sound[int(np.nanargmax([magnitude(stat, per_upload[v][stat]) for v in sound]))],
                     'ratioFaultyOverWorst': f / w if w > 0 else None,
                     'robustZ': ({'faulty': (f - med) / mad, 'soundWorst': (w - med) / mad} if mad > 1e-9
                                 else None),
                     'soundDefined': int(len(vals)),
                     'perFrame': {'faultyWeakest': float(ff.min()) if len(ff) else None,
                                  'faultyStrongest': float(ff.max()) if len(ff) else None,
                                  'soundStrongest': float(sf.max()) if len(sf) else None,
                                  'soundFramesAtOrAboveFaultyWeakest': int((sf >= ff.min()).sum()) if len(ff) else None,
                                  'soundFrames': int(len(sf))}}
    return out


def stability(per_frame, videos):
    out = {}
    for stat in STATS:
        rows = {v: np.array([magnitude(stat, x[stat]) for x in per_frame[v]]) for v in videos}
        rows = {v: r[~np.isnan(r)] for v, r in rows.items()}
        within = [float(r.std(ddof=1)) for r in rows.values() if len(r) > 1]
        means = [float(r.mean()) for r in rows.values() if len(r)]
        out[stat] = {'withinUploadSD': float(np.sqrt(np.mean(np.square(within)))) if within else None,
                     'betweenUploadSD': float(np.std(means, ddof=1)) if len(means) > 1 else None,
                     'perUpload': {v: {'min': float(r.min()), 'max': float(r.max()), 'sd': float(r.std(ddof=1))
                                       if len(r) > 1 else None} for v, r in rows.items() if len(r)}}
    return out


def fewer_frames(parts, sound):
    out = {}
    for k in SUBSETS:
        row = {}
        for stat in SUMMABLE:
            def vals(v):
                return [magnitude(stat, combine([dict(parts[v][i], absd=None) for i in sub])[stat])
                        for sub in itertools.combinations(range(len(parts[v])), k)]
            f = vals(OUTLIER)
            s = [x for v in sound for x in vals(v)]
            row[stat] = {'faultyWeakestSubset': float(np.nanmin(f)), 'soundStrongestSubset': float(np.nanmax(s)),
                         'separates': bool(np.nanmin(f) > np.nanmax(s)),
                         'soundSubsetsAtOrAboveFaultyWeakest': int(np.sum(np.array(s) >= np.nanmin(f))),
                         'soundSubsets': len(s)}
        out[f'{k} frame(s)'] = row
    return out


# ---------------------------------------------------------------- records (results/ JSON only)

def upload_of(key):
    return key.split('_', 1)[1].rsplit('_', 1)[0]


def rank_row(objectives):
    by = {}
    for key, value in objectives.items():
        by.setdefault(upload_of(key), []).append(value)
    means = {u: float(np.mean(v)) for u, v in by.items()}
    med_u = float(np.median(list(means.values())))
    med_w = float(np.median(list(objectives.values())))
    per = {u: {'uploadRatio': round(means[u] / med_u, 3),
               'maxWindowRatio': round(max(by[u]) / med_w, 3),
               'windowRatios': [round(x / med_w, 2) for x in by[u]]} for u in by}
    return {'uploads': len(by), 'windows': len(objectives), 'medianUpload': med_u, 'medianWindow': med_w,
            'perUpload': per}


def records(root):
    rows, excluded = {}, {}
    for study in STUDIES:
        base = f'{root}/results/{study}'
        search = json.load(open(f'{base}/search.json'))
        sel = search['selectedID']
        for c in search['candidates'] + search.get('validated', []):
            if c['id'] == sel:
                rows[f'{study} | {c["split"]} | selected {sel}'] = rank_row(c['pairObjectives'])
        excluded[f'{study} search'] = search.get('excludedPairs')
        test = json.load(open(f'{base}/test.json'))
        excluded[f'{study} test'] = test.get('excludedPairs')
        for r in test['rows']:
            if r['id'] in TEST_ROWS:
                rows[f'{study} | test | {r["id"]}'] = rank_row(r['pairObjectives'])
        del search, test
    return rows, excluded


def candidates(rows):
    found = {}
    for name, row in rows.items():
        study, split, _ = name.split(' | ')
        if split == 'tune':
            continue
        for u, x in row['perUpload'].items():
            key = (study, split, u)
            entry = found.setdefault(key, {'rows': {}, 'flaggedRows': 0, 'rowsSeen': 0})
            entry['rows'][name.split(' | ')[2]] = {'uploadRatio': x['uploadRatio'], 'maxWindowRatio': x['maxWindowRatio'],
                                                   'windowRatios': x['windowRatios']}
            entry['rowsSeen'] += 1
            if x['uploadRatio'] >= UPLOAD_FLAG or x['maxWindowRatio'] >= WINDOW_FLAG:
                entry['flaggedRows'] += 1
    out = []
    for (study, split, u), e in found.items():
        if e['flaggedRows']:
            out.append({'study': study, 'split': split, 'upload': u, 'flaggedInRows': e['flaggedRows'],
                        'rows': e['rowsSeen'], 'maxUploadRatio': max(r['uploadRatio'] for r in e['rows'].values()),
                        'minUploadRatio': min(r['uploadRatio'] for r in e['rows'].values()),
                        'maxWindowRatio': max(r['maxWindowRatio'] for r in e['rows'].values()), 'detail': e['rows']})
    return sorted(out, key=lambda x: -x['maxUploadRatio'])


def clean(x):
    """NaN -> None, numpy scalars -> Python, recursively (strict JSON)."""
    if isinstance(x, dict):
        return {k: clean(v) for k, v in x.items()}
    if isinstance(x, (list, tuple)):
        return [clean(v) for v in x]
    if isinstance(x, (float, np.floating)):
        return None if np.isnan(x) else float(x)
    if isinstance(x, np.integer):
        return int(x)
    if isinstance(x, np.bool_):
        return bool(x)
    return x


def spearman(a, b):
    ra, rb = np.argsort(np.argsort(a)), np.argsort(np.argsort(b))
    return float(np.corrcoef(ra, rb)[0, 1])


def main():
    root = os.path.abspath(sys.argv[1])
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/v10-pair-qa-v1.json'
    started = time.time()
    videos, _ = tr.tune_videos(root)
    limit = int(os.environ.get('V10_QA_LIMIT', '0'))          # timing runs only
    if limit:
        videos = sorted(videos[:limit - 1] + [OUTLIER])
    sound = [v for v in videos if v != OUTLIER]
    grid = tr.Grid(tr.KNOTS)
    frames, forward, corr = load(root, videos, grid)
    print(f'{len(videos)} Tune uploads, {sum(len(f) for f in frames.values())} frame pairs '
          f'({time.time() - started:.0f} s)', flush=True)
    tf = {'louoAll': transforms(grid, forward, videos, None)}
    print(f'louoAll transforms ({time.time() - started:.0f} s)', flush=True)
    tf['louoSound'] = transforms(grid, forward, videos, OUTLIER)
    print(f'louoSound transforms ({time.time() - started:.0f} s)', flush=True)
    del forward

    refit = json.load(open(f'{root}/dataset/analysis/v10-table-refit-v1.json'))['part1']['forwardLOUO']
    result = {}
    parts_all = {}
    for name, tables in tf.items():
        res = {}
        for factor in FACTORS:
            per_upload, per_frame = {}, {}
            for v in videos:
                parts = upload_parts(frames[v], tables[v], factor)
                per_upload[v] = combine(parts)
                per_frame[v] = [combine([p]) for p in parts]
                for p in parts:
                    p['absd'] = None
                    p['lift'] = np.zeros(0)
                if factor == 1 and name == 'louoAll':
                    parts_all[v] = parts
            label = {1: '256x144', 2: '128x72', 4: '64x36'}[factor]
            entry = {'separation': separation(per_upload, per_frame, sound), 'perUpload': per_upload}
            if factor == 1:
                entry['perFrame'] = {v: [{k: x[k] for k in STATS + ('darkPixels',)} for x in per_frame[v]]
                                     for v in videos}
                entry['stability'] = stability(per_frame, videos)
            res[label] = entry
            sep = entry['separation']
            print(f'{name} {label}:', flush=True)
            for stat, s in sep.items():
                if s.get('soundWorst') is None:
                    print(f'  {stat:22s} faulty {s.get("faulty")}  (sound defined {s.get("soundDefined")})')
                    continue
                pf = s['perFrame']
                z = s['robustZ'] or {'faulty': np.nan, 'soundWorst': np.nan}
                print(f'  {stat:22s} faulty {s["faulty"]:8.3f}  sound median {s["soundMedian"]:7.3f}  worst '
                      f'{s["soundWorst"]:7.3f} ({s["soundWorstUpload"]})  F/W {s["ratioFaultyOverWorst"]:.2f}  '
                      f'defined {s["soundDefined"]}  z {z["faulty"]:.1f} vs {z["soundWorst"]:.1f}  frames: faulty min '
                      f'{pf["faultyWeakest"]:.3f}, sound max {pf["soundStrongest"]:.3f}, sound frames >= faulty min '
                      f'{pf["soundFramesAtOrAboveFaultyWeakest"]}/{pf["soundFrames"]}', flush=True)
        result[name] = res

    # reproduction of the refit record (louoAll, 256x144, rms and bias)
    pu = result['louoAll']['256x144']['perUpload']
    repro = {'maxAbsRmsDiff': float(max(abs(pu[v]['rms'] - refit[v]['rms8bit']) for v in videos)),
             'maxAbsBiasDiff': float(max(abs(a - b) for v in videos
                                         for a, b in zip(pu[v]['biasPerChannel'], refit[v]['bias8bit']))),
             'faultyRms': pu[OUTLIER]['rms'], 'soundMedianRms': float(np.median([pu[v]['rms'] for v in sound])),
             'soundMaxRms': float(max(pu[v]['rms'] for v in sound)),
             'record': {'faulty': refit[OUTLIER]['rms8bit'],
                        'soundMedian': float(np.median([refit[v]['rms8bit'] for v in sound])),
                        'soundMax': float(max(refit[v]['rms8bit'] for v in sound))}}
    print('reproduction:', repro, flush=True)

    few = fewer_frames(parts_all, sound)
    for k, row in few.items():
        print(f'fewer frames, {k}: ' + '; '.join(f'{s} faulty-min {r["faultyWeakestSubset"]:.3f} sound-max '
                                                 f'{r["soundStrongestSubset"]:.3f} {"OK" if r["separates"] else "FAIL"}'
                                                 for s, r in row.items()), flush=True)

    # proposal, by the fixed rule
    sep = result['louoAll']['256x144']['separation']
    eligible = [s for s in STATS if sep[s].get('ratioFaultyOverWorst') and sep[s]['ratioFaultyOverWorst'] > 1
                and sep[s]['soundDefined'] == len(sound)
                and sep[s]['perFrame']['soundFramesAtOrAboveFaultyWeakest'] == 0]
    best = max(eligible, key=lambda s: sep[s]['ratioFaultyOverWorst']) if eligible else None
    proposal = None
    if best:
        f, w = sep[best]['faulty'], sep[best]['soundWorst']
        t = float(np.sqrt(f * w))
        t = round(t, 1) if t > 1 else round(t, 3)
        other = result['louoSound']['256x144']['separation'][best]
        proposal = {'statistic': best, 'threshold': t, 'faulty': f, 'soundWorst': w,
                    'soundWorstUpload': sep[best]['soundWorstUpload'], 'perFrame': sep[best]['perFrame'],
                    'marginOverSoundWorst': t / w, 'marginFaultyOverThreshold': f / t,
                    'louoSound': {'faulty': other.get('faulty'), 'soundWorst': other.get('soundWorst')},
                    'lowerResolution': {lab: {'faulty': result['louoAll'][lab]['separation'][best].get('faulty'),
                                              'soundWorst': result['louoAll'][lab]['separation'][best].get('soundWorst')}
                                        for lab in ('128x72', '64x36')},
                    'eligible': {s: sep[s]['ratioFaultyOverWorst'] for s in eligible}}
    print('proposal:', proposal, flush=True)

    # records
    rows, excluded = records(root)
    flagged = candidates(rows)
    tune_rank = {}
    for name, row in rows.items():
        if '| tune |' not in name:
            continue
        ratios = {u: x['uploadRatio'] for u, x in row['perUpload'].items()}
        common = [u for u in ratios if u in pu]
        order = sorted(ratios, key=lambda u: -ratios[u])
        tune_rank[name] = {
            'faultyRankByLoss': order.index(OUTLIER) + 1 if OUTLIER in order else None,
            'faultyUploadRatio': ratios.get(OUTLIER), 'uploads': len(ratios), 'commonWithCache': len(common),
            'top5': [[u, ratios[u]] for u in order[:5]],
            'spearmanLossVsForward': {s: spearman([ratios[u] for u in common], [magnitude(s, pu[u][s]) for u in common])
                                      for s in ('rms', 'bias', 'robustRms', 'share8')}}
        print(f'{name}: faulty rank {tune_rank[name]["faultyRankByLoss"]} of {len(ratios)} '
              f'(ratio {ratios.get(OUTLIER)}), top {tune_rank[name]["top5"][:3]}, spearman '
              f'{ {k: round(x, 2) for k, x in tune_rank[name]["spearmanLossVsForward"].items()} }', flush=True)
    print('candidates by score only (Validation / spent Test):')
    for c in flagged:
        print(f"  {c['study']:15s} {c['split']:10s} {c['upload']:12s} flagged in {c['flaggedInRows']}/{c['rows']} rows  "
              f"upload ratio {c['minUploadRatio']:.2f}-{c['maxUploadRatio']:.2f}  max window {c['maxWindowRatio']:.2f}",
              flush=True)

    json.dump(clean({
        'version': 'v10-pair-qa-v1', 'split': 'tune', 'manifest': 'data_video/youtube-4k-v3/manifest.json',
        'uploads': len(videos), 'faultyPair': OUTLIER, 'framePairCorrelation': corr,
        'units': 'SDR 8-bit code levels (prediction - SDR) x 255; share8: share of sample pixels',
        'heldOut': {'louoAll': 'transform fitted on the other 31 Tune uploads (faulty pair included)',
                    'louoSound': 'transform fitted on the other uploads without Qqzzn4q-MXg'},
        'settings': {'sample': [SAMPLE_LO, SAMPLE_HI, 'every 2nd pixel pooled'], 'darkHdrCodeLuma': DARK,
                     'tolerance': TOL, 'innerRows': INNER, 'minBlackPixels': MIN_BLACK, 'knots': tr.KNOTS,
                     'ridge': tr.RIDGE, 'smooth': tr.SMOOTH, 'uploadFlag': UPLOAD_FLAG, 'windowFlag': WINDOW_FLAG},
        'reproduction': repro, 'transforms': result, 'fewerFrames': few, 'proposal': proposal,
        'records': {'note': 'CANDIDATES BY SCORE ONLY, not diagnosed: per-window objectives from results/ JSON; no '
                            'Validation or Test media was read', 'flagged': flagged, 'tuneCalibration': tune_rank,
                    'excludedPairs': excluded,
                    'rows': {n: {k: r[k] for k in ('uploads', 'windows', 'medianUpload', 'medianWindow')}
                             for n, r in rows.items()}},
        'seconds': round(time.time() - started)}), open(output, 'w'), indent=1, allow_nan=False)


if __name__ == '__main__':
    main()
