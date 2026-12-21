"""v10 follow-up A: what is the HDR peek worth on top of the better static table? (Tune only, cached frames only;
nothing is decoded, probed or opened except the trim fit's cached .npy frames.)

Question. v10_hdr_peek.py measured the peek (fit a per-video correction on a few moments of the upload's HDR
rendition, score it on another time section of the same upload) on top of calibrated-v9-youtube's table
(youtube-hlg-lut-v1), which was fitted on these same uploads. Part of its 9-10% was that table's own error, which the
refit recipe of v10_table_refit.py (row 7: least absolute error, faulty pair Qqzzn4q-MXg not in training, near-white
constraint; the recipe of youtube-hlg-lut-v2-candidate.json) removes. Here the peek is measured on top of that recipe,
with the static table of every upload fitted WITHOUT that upload.

Frames, units, masks: as v10_hdr_peek.py / v10_table_refit.py (trim-fit cache, 9 frames per Tune upload of
youtube-4k-v3 at 10%...90% of the duration, 256x144 R'G'B'; pairs whose luma planes correlate below 0.9 dropped, none
are in Tune). Pixels: fc.frame_rows with code luma > 0.03 (master > 0.5 nit, decode > 0).
- luminance: target y = t - 0.95 x L_fold(SDR R'G'B') - level_fold; error = mean |y - correction| over the scored
  pixels (pooled over the scored frames), per upload, then mean over uploads.
- chroma ("the existing chroma unit", v10_table_refit's): target c - C_fold(SDR R'G'B') on chroma-ok pixels, chroma
  trim 1, no level; error = mean |target - correction|.

What is held out, exactly
- Static table: for every upload v, L_fold / C_fold are v10_table_refit.fit(recipe of row 7) on the Tune uploads
  other than v and other than Qqzzn4q-MXg (30 uploads for a sound v; 31 for the faulty pair itself, which makes its
  fold table the candidate table). level_fold = pooled median residual over the fold's training uploads
  (Scorer.level: every 4th masked pixel). Nothing of v enters its fold. The 32 fold tables are cached in
  .build/tmp/v10-peek-qa/fold-tables-v1.npz (and row 1, the v1 recipe, for the sanity check).
- Peek, as v10_hdr_peek.py variant A: the 9 frames form three time thirds (frames 0-2, 3-5, 6-8). Each third in turn is
  scored; the peek frames are every subset of size n = 1, 2, 3, 6 of the other six frames (6, 15, 20, 1 subsets).
  Per upload: mean over (scored third, subset) of the pooled error on the scored third. The matched static row is the
  same aggregation with no correction.
- Forms (each shrunk towards the static table, i.e. no correction): level (median of the peek pixels x n/(n+lambda));
  12-coefficient curve (code-luma hats and hats x saturation; per-frame IRLS normal equations summed over the peek
  frames, ridge OWN_RIDGE + lambda); 9^3 table (pooled normal equations at weight n x TOTAL_WEIGHT plus lambda x
  forward_check's penalty). lambda grids are v10_hdr_peek's.
- lambda is chosen per scored upload as the grid value with the lowest mean error over the OTHER sound uploads under
  the same protocol: for a sound upload over the other 30 sound ones, for the faulty pair over the 31 sound ones. The
  scored frames of an upload are never used to choose its lambda.
- Leak not removed (stated, small): the OTHER uploads' fold tables were fitted with the scored upload in training;
  that touches only the lambda choice.

Rows
- sanity: (i) fold tables reproduce v10-table-refit-v1.json per upload (row 1: 0.0849, row 7: 0.0748, 31 scored);
  (ii) the faulty pair's fold table equals youtube-hlg-lut-v2-candidate.json; (iii) the peek on top of v9's table
  (youtube-hlg-lut-v1, all-32 pooled level, as recorded) reproduces v10-hdr-peek-v1.json withoutOutliers (level and
  curve forms; curve n=3 -9.8%).
- luminance: per form and n, mean over the 31 sound uploads of the matched static error and of the peek error, the
  gain, lambda chosen, and the per-upload gain distribution (> 5%, > 0, < 0, quantiles); the faulty pair separately
  (static, peek, against the sound uploads' static range).
- chroma: level and curve forms only (the 9^3 form is skipped: it is the costly one and the luminance 9^3 rows say
  whether it adds anything over the curve).

Usage: python3 -I v10_peek_on_v2.py REPO_ROOT [OUTPUT_JSON]
(V10_PEEK_LIMIT=N in the environment restricts to N uploads for a timing run; never cached, not for results.)
"""
import itertools
import json
import os
import sys
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import forward_check as fc  # noqa: E402
import scene_adaptive_ceiling as sac  # noqa: E402
import v10_hdr_peek as pk  # noqa: E402
import v10_knobs as kn  # noqa: E402
import v10_table_refit as tr  # noqa: E402

OUTLIER = tr.OUTLIER
TONE = tr.TONE
RECIPES = {'row1': {}, 'row7': {'loss': 'l1', 'exclude': True, 'constraint': True}}
RECORD_ROWS = {'row1': '1 v1 recipe (ridge 1, smooth 10, squared)',
               'row7': '7 combination: outlier not in training + [3a least absolute error (IRLS)] + near-white constraint'}
PEEKS = pk.PEEKS
LAMBDAS = pk.LAMBDAS
LUT_KNOTS = kn.LUT_KNOTS
GAIN_BAR = 0.05
WORK = '.build/tmp/v10-peek-qa'
LIMIT = int(os.environ.get('V10_PEEK_LIMIT', '0'))      # timing runs only (uploads); never cached


def load_frames(root, video):
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    frames = []
    for index in range(len(trim.FRACTIONS)):
        paths = [f'{cache}/{video}_{role}_{index}.npy' for role in ('sdr', 'hdr')]
        if not all(os.path.exists(p) for p in paths):
            raise SystemExit(f'trim-fit frame cache missing for {video} frame {index}; stopping (no decoding)')
        sdr, hdr = (np.load(p).astype(np.float64) / 65535 for p in paths)
        if np.corrcoef((sdr @ trim.L709).ravel(), (hdr @ trim.L2020).ravel())[0, 1] >= 0.9:
            frames.append((index, sdr, hdr))
    return frames


# ---------------------------------------------------------------- phase 1: the held-out static tables

def fold_tables(root, videos):
    path = f'{root}/{WORK}/fold-tables-v1.npz'
    if not LIMIT and os.path.exists(path):
        z = np.load(path, allow_pickle=False)
        assert list(z['videos']) == videos, 'cached fold tables are for another upload list'
        print(f'fold tables from cache {path}', flush=True)
        return {k: z[k] for k in z.files}
    grid = tr.Grid(tr.KNOTS)
    data = {v: tr.Upload(v, load_frames(root, v), grid) for v in videos}
    scorer = tr.Scorer(data)
    out = {'videos': np.array(videos)}
    for name, recipe in RECIPES.items():
        t0 = time.time()
        lums, chromas, levels, scores = [], [], [], []
        for i, held in enumerate(videos):
            train = [v for v in videos if v != held and not (recipe.get('exclude') and v == OUTLIER)]
            lum, chroma, _ = tr.fit(grid, data, train, recipe, tr.SEED + i, scorer)
            lum, chroma, _ = tr.finish(lum, chroma, grid.n)
            level = scorer.level(lum, train, TONE)
            s = scorer.upload(lum, chroma, held, {TONE: level})
            lums.append(lum)
            chromas.append(chroma)
            levels.append(level)
            scores.append([s[f'lum{TONE}'], s['chroma']])
        out[f'{name}_lum'], out[f'{name}_chroma'] = np.array(lums), np.array(chromas)
        out[f'{name}_level'], out[f'{name}_score'] = np.array(levels), np.array(scores)
        print(f'fold tables {name}: {time.time() - t0:.0f} s', flush=True)
    del data, scorer
    if not LIMIT:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        np.savez(path, **out)
    return out


# ---------------------------------------------------------------- phase 2: the peek

def third_of(index):
    return index // 3


def apply_table(table, rgb):
    index, w = fc._corners(rgb, round(len(table) ** (1 / 3)))
    return np.einsum('pk,pk->p', w, table[index])


def peek_table(index, rgb, y, forms):
    """index: frame index per frame; rgb, y: per-frame arrays (scored pixels). Returns
    table[form][n][lambda j] -> list of errors over (scored third, subset), and the matched static error."""
    nf = len(index)
    designs = [kn.curve_design(trim.code_luma(r), trim.saturation(r)) for r in rgb] if 'curve' in forms else None
    normals = [sac.own_coefficients(d, yy)[1] for d, yy in zip(designs, y)] if designs else None
    corners = [fc._corners(r, LUT_KNOTS) for r in rgb] if 'lut' in forms else None
    by_third = [[i for i in range(nf) if third_of(index[i]) == t] for t in range(3)]
    assert all(len(b) == 3 for b in by_third), 'every upload has its 9 frames'
    table = {form: {n: [[] for _ in LAMBDAS[form]] for n in PEEKS} for form in forms}
    matched = []
    eye = np.eye(2 * sac.KNOTS)
    penalty = fc._penalty(LUT_KNOTS) if 'lut' in forms else None
    for scored in by_third:
        pool = [i for i in range(nf) if i not in scored]
        ys = np.concatenate([y[i] for i in scored])
        matched.append(float(np.mean(np.abs(ys))))

        def err(corrections):
            return float(np.mean(np.abs(ys - np.concatenate(corrections))))
        for n in PEEKS:
            for subset in itertools.combinations(pool, n):
                if 'level' in forms:
                    med = float(np.median(np.concatenate([y[i] for i in subset])))
                    for j, lam in enumerate(LAMBDAS['level']):
                        c = 0.0 if np.isinf(lam) else med * n / (n + lam)
                        table['level'][n][j].append(float(np.mean(np.abs(ys - c))))
                if 'curve' in forms:
                    ata = sum(normals[i][0] for i in subset)
                    atb = sum(normals[i][1] for i in subset)
                    for j, lam in enumerate(LAMBDAS['curve']):
                        c = np.zeros(len(atb)) if np.isinf(lam) else np.linalg.solve(ata + (sac.OWN_RIDGE + lam) * eye, atb)
                        table['curve'][n][j].append(err([designs[i] @ c for i in scored]))
                if 'lut' in forms:
                    a, b = fc.equations(np.concatenate([rgb[i] for i in subset]),
                                        np.concatenate([y[i] for i in subset])[:, None], LUT_KNOTS)
                    a, b = a * n, b[:, 0] * n
                    for j, lam in enumerate(LAMBDAS['lut']):
                        values = np.zeros(len(b)) if np.isinf(lam) else np.linalg.solve(a + lam * penalty, b)
                        table['lut'][n][j].append(err([np.einsum('pk,pk->p', corners[i][1], values[corners[i][0]])
                                                       for i in scored]))
    return {form: {n: [float(np.mean(e)) for e in table[form][n]] for n in PEEKS} for form in forms}, \
        float(np.mean(matched))


def summarise(tables, matched, sound, faulty=None):
    """Rows over the sound uploads (lambda chosen on the other sound uploads) and the faulty pair (lambda chosen on all
    sound uploads)."""
    forms = list(next(iter(tables.values())))
    m = np.array([matched[v] for v in sound])
    rows = {'static (same scored frames)': float(m.mean())}
    gain, chosen, per_upload, dist, faulty_rows = {}, {}, {}, {}, {}
    for form in forms:
        for n in PEEKS:
            name = f'{form} n={n}'
            t = np.array([tables[v][form][n] for v in sound])            # uploads x lambdas
            values, picks = [], []
            for u in range(len(sound)):
                j = int(np.argmin(np.delete(t, u, 0).mean(0)))
                values.append(t[u, j])
                picks.append(str(LAMBDAS[form][j]))
            values = np.array(values)
            rows[name] = float(values.mean())
            gain[name] = 1 - rows[name] / rows['static (same scored frames)']
            chosen[name] = {p: picks.count(p) for p in sorted(set(picks), key=picks.index)}
            g = 1 - values / m
            per_upload[name] = dict(zip(sound, map(float, g)))
            dist[name] = {'gainOver5pc': int((g > GAIN_BAR).sum()), 'gainOver0': int((g > 0).sum()),
                          'loses': int((g < 0).sum()), 'uploads': len(sound),
                          'quantiles10_25_50_75_90': np.percentile(g, [10, 25, 50, 75, 90]).round(4).tolist(),
                          'min': float(g.min()), 'max': float(g.max())}
            if faulty is not None:
                j = int(np.argmin(t.mean(0)))
                e = tables[faulty][form][n][j]
                faulty_rows[name] = {'peek': e, 'static': matched[faulty], 'gain': 1 - e / matched[faulty],
                                     'lambda': str(LAMBDAS[form][j]),
                                     'bestLambdaInHindsight': float(min(tables[faulty][form][n]))}
    out = {'rows': rows, 'gainVsStatic': gain, 'lambdaChosen': chosen, 'perUploadGainDistribution': dist,
           'perUploadGain': per_upload, 'perUploadStatic': dict(zip(sound, m.tolist()))}
    if faulty is not None:
        out['faultyPair'] = {'video': faulty, 'rows': faulty_rows,
                             'soundStaticRange': [float(m.min()), float(np.median(m)), float(m.max())]}
    return out


def show(title, s):
    base = s['rows']['static (same scored frames)']
    print(title, flush=True)
    print(f"  {'static (same scored frames)':28s} {base:.4f}")
    for name, value in s['rows'].items():
        if name in s['gainVsStatic']:
            d = s['perUploadGainDistribution'][name]
            extra = ''
            if 'faultyPair' in s:
                f = s['faultyPair']['rows'][name]
                extra = f"  faulty {f['static']:.4f}->{f['peek']:.4f} ({f['gain']:+.1%})"
            print(f"  {name:28s} {value:.4f}  {s['gainVsStatic'][name]:+.1%}  >5%: {d['gainOver5pc']:2d}  "
                  f"lose: {d['loses']:2d}  median {d['quantiles10_25_50_75_90'][2]:+.3f}  {s['lambdaChosen'][name]}{extra}",
                  flush=True)


def main():
    root = os.path.abspath(sys.argv[1])
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/v10-peek-on-v2-v1.json'
    started = time.time()
    videos, _ = tr.tune_videos(root)
    if LIMIT:
        videos = sorted(videos[:LIMIT - 1] + [OUTLIER]) if OUTLIER in videos else videos[:LIMIT]
    print(f'{len(videos)} Tune uploads', flush=True)
    sound = [v for v in videos if v != OUTLIER]

    # ---- phase 1
    folds = fold_tables(root, videos)
    refit = json.load(open(f'{root}/dataset/analysis/v10-table-refit-v1.json'))
    sanity = {}
    for name, row in RECORD_ROWS.items():
        got = folds[f'{name}_score']
        want = np.array([[refit['perUpload'][row][v][f'lum{TONE}'], refit['perUpload'][row][v]['chroma']] for v in videos])
        idx = [videos.index(v) for v in sound]
        sanity[f'{name} fold tables vs record'] = {
            'luminance31': float(got[idx, 0].mean()), 'recordLuminance31': float(want[idx, 0].mean()),
            'chroma31': float(got[idx, 1].mean()), 'recordChroma31': float(want[idx, 1].mean()),
            'maxAbsDiffPerUploadLuminance': float(np.abs(got[:, 0] - want[:, 0]).max()),
            'maxAbsDiffPerUploadChroma': float(np.abs(got[:, 1] - want[:, 1]).max())}
        print(f'sanity {name}: {sanity[f"{name} fold tables vs record"]}', flush=True)
    cand = json.load(open(f'{root}/dataset/analysis/youtube-hlg-lut-v2-candidate.json'))
    o = videos.index(OUTLIER)
    sanity['faulty fold table vs candidate (max abs)'] = {
        'luminance': float(np.abs(folds['row7_lum'][o] - np.array(cand['luminance'])).max()),
        'chroma': float(np.abs(folds['row7_chroma'][o] - np.array(cand['chroma'])).max())}
    print('sanity faulty fold = candidate:', sanity['faulty fold table vs candidate (max abs)'], flush=True)

    # ---- phase 2, pass 1: v9's pooled level over all uploads (as v10_hdr_peek / kn.load_compact)
    v1 = json.load(open(f'{root}/dataset/analysis/youtube-hlg-lut-v1.json'))
    v1_lum = np.asarray(v1['luminance'], float)
    raw = []
    for v in videos:
        for _, s, h in load_frames(root, v):
            r = fc.frame_rows(s, h)
            r = r[r[:, 0] > fc.CODE_LUMA_FLOOR]
            raw.append(r[:, 2] - TONE * apply_table(v1_lum, r[:, 5:8]))
    v9_level = float(np.median(np.concatenate(raw)))
    del raw
    print(f'v9 pooled level {v9_level:.5f}', flush=True)

    # ---- phase 2, pass 2: per upload, the peek tables on each base
    lum_tables, lum_matched, v9_tables, v9_matched, chr_tables, chr_matched = {}, {}, {}, {}, {}, {}
    for k, v in enumerate(videos):
        t0 = time.time()
        frames = load_frames(root, v)
        index, rgb, t, c, ok = [], [], [], [], []
        for i, s, h in frames:
            r = fc.frame_rows(s, h)
            r = r[r[:, 0] > fc.CODE_LUMA_FLOOR]
            index.append(i)
            rgb.append(r[:, 5:8].copy())
            t.append(r[:, 2].copy())
            c.append(r[:, 4].copy())
            ok.append(r[:, 3] > 0.5)
        del frames
        lum_f, chr_f, lvl_f = folds['row7_lum'][k], folds['row7_chroma'][k], float(folds['row7_level'][k])
        y = [tt - TONE * apply_table(lum_f, rr) - lvl_f for tt, rr in zip(t, rgb)]
        lum_tables[v], lum_matched[v] = peek_table(index, rgb, y, ('level', 'curve', 'lut'))
        y9 = [tt - TONE * apply_table(v1_lum, rr) - v9_level for tt, rr in zip(t, rgb)]
        v9_tables[v], v9_matched[v] = peek_table(index, rgb, y9, ('level', 'curve'))
        rgb_ok = [rr[o_] for rr, o_ in zip(rgb, ok)]
        yc = [(cc - apply_table(chr_f, rr))[o_] for cc, rr, o_ in zip(c, rgb, ok)]
        chr_tables[v], chr_matched[v] = peek_table(index, rgb_ok, yc, ('level', 'curve'))
        print(f'  {k + 1:2d}/{len(videos)} {v}: static {lum_matched[v]:.4f}  curve n=3 (lambda 0) '
              f'{lum_tables[v]["curve"][3][0]:.4f}  lut n=3 (30) {lum_tables[v]["lut"][3][3]:.4f}  '
              f'v9 {v9_matched[v]:.4f}  chroma {chr_matched[v]:.4f}  {time.time() - t0:.1f} s', flush=True)

    # ---- sanity (iii): peek on v9 against the recorded v10-hdr-peek-v1 rows (31 sound uploads)
    peek_record = json.load(open(f'{root}/dataset/analysis/v10-hdr-peek-v1.json'))['variantA']['withoutOutliers']
    s9 = summarise(v9_tables, v9_matched, sound)
    show('sanity: peek on v9 table (31 sound uploads, all-32 pooled level)', s9)
    sanity['peek on v9 vs v10-hdr-peek-v1 withoutOutliers'] = {
        name: {'got': s9['rows'][name], 'record': peek_record['rows'][rec],
               'gotGain': s9['gainVsStatic'].get(name, 0.0), 'recordGain': peek_record['gainVsMatchedV9'][rec]}
        for name, rec in [('static (same scored frames)', 'v9 (same scored frames)')] +
        [(f'{f} n={n}', f'{f} n={n}') for f in ('level', 'curve') for n in PEEKS]}
    if not LIMIT:
        rec_pu = peek_record['perUpload']
        sanity['peek on v9: max abs per-upload diff (curve n=3, level n=3)'] = {
            name: float(max(abs((1 - s9['perUploadGain'][name][v]) * s9['perUploadStatic'][v] - rec_pu[name][v])
                            for v in sound)) for name in ('curve n=3', 'level n=3')}
        print('sanity peek-on-v9 per-upload:', sanity['peek on v9: max abs per-upload diff (curve n=3, level n=3)'])

    # ---- the answers
    lum = summarise(lum_tables, lum_matched, sound, OUTLIER if OUTLIER in videos else None)
    show('luminance: peek on top of the held-out row-7 table (31 sound uploads; faulty pair separately)', lum)
    chroma = summarise(chr_tables, chr_matched, sound, OUTLIER if OUTLIER in videos else None)
    show('chroma: peek on top of the held-out row-7 chroma table (existing chroma unit)', chroma)

    json.dump({
        'version': 'v10-peek-on-v2-v1', 'split': 'tune', 'manifest': 'data_video/youtube-4k-v3/manifest.json',
        'uploads': len(videos), 'soundUploads': len(sound), 'faultyPair': OUTLIER,
        'units': {'luminance': 'mean |log2 luminance residual| (code luma > 0.03), tone 0.95, level = fold training '
                               'median; per upload (pooled over scored frames, mean over thirds and subsets), then '
                               'mean over uploads',
                  'chroma': 'mean |log2 chroma residual - C_fold| over chroma-ok pixels, same aggregation'},
        'heldOut': {'staticTable': 'per upload, v10_table_refit row-7 recipe fitted without that upload and without '
                                   'Qqzzn4q-MXg; level from the fold training uploads',
                    'peek': 'scored on one time third; peek frames from the other two thirds',
                    'lambda': 'chosen on the other sound uploads (31 sound for the faulty pair)',
                    'leak': "other uploads' fold tables saw the scored upload (lambda choice only)"},
        'lambdaGrid': {k: [str(x) for x in g] for k, g in LAMBDAS.items()},
        'v9PooledLevel': v9_level, 'sanity': sanity, 'peekOnV9Sound31': s9,
        'luminance': lum, 'chroma': chroma, 'chromaFormsSkipped': ['lut (9^3)'],
        'foldLevels': dict(zip(videos, map(float, folds['row7_level']))),
        'videos': videos, 'limitedTimingRun': bool(LIMIT), 'seconds': round(time.time() - started)},
        open(output, 'w'), indent=1)


if __name__ == '__main__':
    main()
