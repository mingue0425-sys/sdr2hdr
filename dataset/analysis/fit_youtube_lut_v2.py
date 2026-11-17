"""youtube-hlg-lut-v2: the v10 table (row-7 luminance plus three colour forms), its constraints, record and checks.

Spec: docs/superpowers/specs/2026-11-16-calibrated-v10-youtube-design.md, "The table". Data: the trim fit's cached Tune
frames (.build/tmp/youtube-trim-fit/, loaded by v10_joint_table.load; nothing is decoded), the sound Tune uploads of the
pair-quality record (dataset/analysis/v10-pair-quality-v1.json, splits.tune: every upload neither failed nor unchecked).
Every upload has the same weight.

Forms (17^3 knots over SDR R'G'B', index (r * 17 + g) * 17 + b, knot k at k / 16):
  luminance       row 7 (v10_table_refit / v10_joint_table: L1 IRLS 6 steps, weights 1 / max(|r|, 0.01), ridge 1,
                  smoothing 10, near-white constraint, clip [-1, 0.5], low corner takes knot (1, 1, 1), shift so the
                  max is 0); trilinear;
  lut-v2-709      rival (i): log2 chroma at constant BT.709 luminance, capped inside BT.709 (the candidate's `chroma`);
  lut-v2-scale    rival (ii): one log2 scale of (Ct, Cp) at constant I, clip [-1, 0.5]; trilinear;
  lut-v2-offsets  form (iii): (dT, dP), T = Ct / 2, targets T, P of the master - of the decode rescaled to the master's
                  luminance; L1 IRLS 6 steps, weights 1 / max(|r|, 1/720), ridge 1, smoothing 10; knots with every
                  index <= 1 hold 0. Constraint 1: read and fitted with a tetrahedral blend whose 17 diagonal knots hold
                  0 ('tetra'); fallback: trilinear times a smoothstep ramp in SDR code saturation 0 -> 0.05 ('ramp').
                  Constraint 2: 720 |(dT, dP)| <= 30 per knot (fallback 40), projected after every IRLS solve.
Colour step (forms ii, iii), after the tone curve and level, in BT.2020 nits at SDR white 203.30556: ICtCp, add
(2 dT, dP) or scale (Ct, Cp), back, rescale to the luminance before the step, then the Display P3 limit (toward neutral
at constant luminance).

Held-out scoring (louo; one fold per sound Tune upload, trained on the others): as v10_joint_table's rows (tone 0.95,
no curve, level = pooled median over the fold's training uploads, colour part of dE ITP = 720 |(dT, dP)| of output vs
master, code luma > 0.03, per upload then mean), plus through the curve (constraint 4): v6's curve at each frame's
steady state (v10_colour.load / v10_onscreen.proxy_state), tone 0.95, level 6.8148537, colour step after the curve.
`unconstrained` is v10_joint_table's "row7 | c L1 P3 clip" (recorded 5.376, 31 scored).

Usage:
  python3 -I fit_youtube_lut_v2.py louo ROOT [--variants fallback]
  python3 -I fit_youtube_lut_v2.py summarise ROOT
  python3 -I fit_youtube_lut_v2.py final ROOT
  python3 -I fit_youtube_lut_v2.py check ROOT RECORD --tone T [--out FILE]
  python3 -I fit_youtube_lut_v2.py fixture ROOT RECORD
Exit codes: 2 missing inputs, 3 the unconstrained fit does not reproduce 5.376, 4 fallback folds needed (run
`louo ROOT --variants fallback`).
"""
import sys

sys.dont_write_bytecode = True

import argparse  # noqa: E402
import hashlib  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
import resource  # noqa: E402
import time  # noqa: E402

import numpy as np  # noqa: E402

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_lut as lutfit  # noqa: E402
import fit_youtube_trim as trim  # noqa: E402
import v10_colour as vc  # noqa: E402
import v10_joint_table as vj  # noqa: E402
import v10_onscreen as vo  # noqa: E402
import v10_table_refit as tr  # noqa: E402

VERSION = 'youtube-hlg-lut-v2'
KNOTS = 17
TONE, LEVEL, WHITE = vc.TONE, vc.LEVEL, vc.WHITE        # 0.95, 6.8148537, 203.30556
PEAK = vj.PEAK
IRLS_STEPS = vj.IRLS_STEPS
COLOUR_FLOOR = vj.COLOUR_FLOOR                           # 1 / 720: 1 dE ITP
DE = 720.0
RAMP_TOP = vj.GREY_SAT                                   # 0.05
HOLD_MU = 1e12                                           # penalty that holds a knot at 0 (then set exactly)
CURVE_STATE = (1.0, 0.01, 0.1125)                        # v10_onscreen.output_units' fixed state (TA 1, neutral band)
RISE_MAX, COST_MAX_PERCENT = 0.06, 1.0
GAIN_MIN = {'offsets': 0.128, 'scale': 0.076}
UNCONSTRAINED_RECORDED, UNCONSTRAINED_TOLERANCE = 5.376, 0.005
GREY_MAX, FALL_MAX = 0.01, 1e-6
FAILED_EXPECTED = ['Qqzzn4q-MXg']
FORMS = ('lut-v2-709', 'lut-v2-scale', 'lut-v2-offsets')
BLEND_NAMES = {'tetra': 'tetrahedral', 'ramp': 'trilinear-saturation-ramp'}
BLEND_KEYS = {v: k for k, v in BLEND_NAMES.items()}
BASE_VARIANTS = ('unconstrained', 'tetra', 'tetra_cap30', 'scale', 'chroma709')
LAYOUT = 'index = (r * knots + g) * knots + b; knot k at code k / (knots - 1)'
PAIR_QUALITY = 'dataset/analysis/v10-pair-quality-v1.json'
CANDIDATE = 'dataset/analysis/youtube-hlg-lut-v2-candidate.json'
FIT_RECORD = 'dataset/analysis/youtube-hlg-lut-v2-fit.json'
RECORD = 'dataset/analysis/youtube-hlg-lut-v2.json'
LOUO_DIR = '.build/tmp/youtube-hlg-lut-v2-louo'
M709_2020 = trim.M709_2020


# --------------------------------------------------------------------------------------------------- blends

def _tetra(rgb, n):
    """Freudenthal split of each cell: corners base, + e_max, + e_max + e_mid, + (1, 1, 1) by sorted fractional parts."""
    p = np.clip(np.asarray(rgb, float).reshape(-1, 3), 0, 1) * (n - 1)
    i = np.minimum(p.astype(int), n - 2)
    f = p - i
    order = np.argsort(-f, axis=1, kind='stable')
    fs = np.take_along_axis(f, order, 1)
    w = np.column_stack([1 - fs[:, 0], fs[:, 0] - fs[:, 1], fs[:, 1] - fs[:, 2], fs[:, 2]])
    rows = np.arange(len(p))
    bits = np.zeros((len(p), 4, 3), int)
    bits[rows, 1, order[:, 0]] = 1
    bits[:, 2] = bits[:, 1]
    bits[rows, 2, order[:, 1]] = 1
    bits[:, 3] = 1
    corner = i[:, None, :] + bits
    return (corner[..., 0] * n + corner[..., 1]) * n + corner[..., 2], w, bits


def tetra_weights(rgb, n=KNOTS):
    """(idx (N, 4) knot indices, w (N, 4)); on R' = G' = B' only diagonal knots get weight."""
    idx, w, _ = _tetra(rgb, n)
    return idx, w


def diagonal_knots(n):
    k = np.arange(n)
    mask = np.zeros((n, n, n), bool)
    mask[k, k, k] = True
    return mask.ravel()


def low_corner_knots(n):
    mask = np.zeros((n, n, n), bool)
    mask[:2, :2, :2] = True
    return mask.ravel()


def saturation_ramp(rgb):
    """smoothstep 0 -> 1 over SDR code saturation (fit_youtube_trim.saturation) 0 ... 0.05."""
    return vo.smoothstep(0.0, RAMP_TOP, trim.saturation(np.asarray(rgb, float)))


def offsets_at(dt, dp, rgb, blend):
    """(dT, dP) at SDR codes; blend 'tetra', 'ramp' (trilinear x saturation ramp) or 'trilinear'."""
    dt, dp = np.asarray(dt, float), np.asarray(dp, float)
    n = round(len(dt) ** (1 / 3))
    rgb = np.asarray(rgb, float).reshape(-1, 3)
    if blend == 'tetra':
        idx, w = tetra_weights(rgb, n)
        return (w * dt[idx]).sum(1), (w * dp[idx]).sum(1)
    look = vj.Lookup(rgb, n)
    a, b = look(dt), look(dp)
    if blend == 'ramp':
        r = saturation_ramp(rgb)
        return a * r, b * r
    assert blend == 'trilinear', blend
    return a, b


class TetraGrid(tr.Grid):
    """v10_table_refit.Grid with tetrahedral weights: the 4 corners lie in one cell, so the 27-point stencil, data_mv,
    smooth_mv and solve apply unchanged."""

    def equations(self, centers, targets, weight):
        idx, w, bits = _tetra(centers, self.n)
        k = self.k
        weight = np.broadcast_to(np.asarray(weight, float), (len(w),))
        stencil = np.zeros(27 * k)
        for a in range(4):
            for b in range(4):
                d = bits[:, b] - bits[:, a] + 1
                o = d[:, 0] * 9 + d[:, 1] * 3 + d[:, 2]
                stencil += np.bincount(o * k + idx[:, a], weights=w[:, a] * w[:, b] * weight, minlength=27 * k)
        targets = np.asarray(targets, float).reshape(len(w), -1)
        rhs = np.column_stack([np.bincount(idx.ravel(), weights=(w * (weight * targets[:, c])[:, None]).ravel(),
                                           minlength=k) for c in range(targets.shape[1])])
        return stencil.reshape(27, k), rhs


_TETRA_GRIDS = {}


def tetra_grid(n):
    if n not in _TETRA_GRIDS:
        _TETRA_GRIDS[n] = TetraGrid(n)
    return _TETRA_GRIDS[n]


class Hold:
    """Penalty term for v10_table_refit.solve (its `constraint` hook) that holds the masked knots at 0."""

    def __init__(self, mask):
        self.weight = np.asarray(mask, float) * HOLD_MU

    def diag(self):
        return self.weight

    def rhs(self):
        return np.zeros_like(self.weight)

    def mv(self, x):
        return self.weight * x


# --------------------------------------------------------------------------------------------------- fits

def cap_offsets(dt, dp, cap_de):
    """Scale each knot's (dT, dP) down to 720 |(dT, dP)| = cap_de where it is above; others unchanged."""
    dt, dp = np.asarray(dt, float), np.asarray(dp, float)
    size = DE * np.hypot(dt, dp)
    over = size > cap_de
    f = np.where(over, cap_de / np.where(over, size, 1.0), 1.0)
    return np.where(over, dt * f, dt), np.where(over, dp * f, dp)


def fit_offsets(grid, data, train, blend='tetra', cap=None):
    """Form (iii): L1 IRLS of the (dT, dP) vector over the training uploads (v10_joint_table.Upload: pixels, cells,
    targets `tp`), started from the squared fit under the same blend and holds; the cap is projected after every
    solve. Returns (dT, dP) with the held knots exactly 0."""
    assert blend in ('tetra', 'ramp'), blend
    n = grid.n
    held = low_corner_knots(n) | (diagonal_knots(n) if blend == 'tetra' else np.zeros(n ** 3, bool))
    g = tetra_grid(n) if blend == 'tetra' else grid
    hold = Hold(held)
    ramp = {v: saturation_ramp(data[v].rgb) for v in train} if blend == 'ramp' else None

    def equations(weights):
        stencil, rhs = None, None
        for v in train:
            u = data[v]
            tp = u.tp.astype(float)
            if ramp is None:
                pw, target = weights[v], tp
            else:      # pixel row rho * phi: weight rho^2, target tp / rho (rho = 0 rows carry no weight)
                rho = ramp[v]
                pw = weights[v] * rho ** 2
                target = np.where((rho > 0)[:, None], tp / np.maximum(rho, 1e-12)[:, None], 0.0)
            s, r = u.weighted_equations(g, pw, target)
            stencil = s if stencil is None else stencil + s
            rhs = r if rhs is None else rhs + r
        return stencil, rhs

    def solve(stencil, rhs, xs):
        out = [tr.solve(g, stencil, rhs[:, k], x0=None if xs is None else xs[k], constraint=hold) for k in range(2)]
        out = [np.where(held, 0.0, x) for x in out]
        return list(cap_offsets(*out, cap)) if cap else out

    xs = solve(*equations({v: np.ones(len(data[v].t)) for v in train}), None)
    for _ in range(IRLS_STEPS):
        weights = {}
        for v in train:
            u = data[v]
            pred = np.column_stack(offsets_at(xs[0], xs[1], u.centers, 'tetra' if blend == 'tetra' else 'trilinear'))
            pred = pred[u.inverse]
            if ramp is not None:
                pred = pred * ramp[v][:, None]
            r = np.sqrt(((u.tp.astype(float) - pred) ** 2).sum(1))
            weights[v] = 1 / np.maximum(r, COLOUR_FLOOR)
        scale = np.mean(np.concatenate(list(weights.values())))
        xs = solve(*equations({v: w / scale for v, w in weights.items()}), xs)
        del weights
    return xs[0], xs[1]


def fit_unconstrained(grid, data, train, s, r):
    """v10_joint_table's "c L1": squared start, its trilinear IRLS, low corner set to 0 afterwards."""
    x0 = [tr.solve(grid, s, r[:, vj.COL['T']]), tr.solve(grid, s, r[:, vj.COL['P']])]
    xs = vj.irls(grid, data, train, x0, lambda u: u.tp.astype(float), COLOUR_FLOOR, False)
    return vj.low_corner(xs[0], grid.n), vj.low_corner(xs[1], grid.n)


def fit_luminance(grid, data, train, s, r):
    """Row 7 as v10_joint_table runs it: squared start, constrained L1 IRLS, finish. Returns (table, shift)."""
    raw = tr.solve(grid, s, r[:, vj.COL['lum']])
    target = lambda u: np.clip(u.t.astype(float), -1.5, 1.5)[:, None]  # noqa: E731
    l1 = vj.irls(grid, data, train, [raw], target, vj.LUM_FLOOR, True)[0]
    lum, _, shift = tr.finish(l1, np.zeros_like(l1), grid.n)
    return lum, shift


def fit_chroma(grid, s, r, column):
    """Squared v1-recipe chroma column, low corner 0, clip [-1, 0.5] (rival i: 'chroma'; rival ii: 'chromaICtCp')."""
    return vj.finish_chroma(tr.solve(grid, s, r[:, vj.COL[column]]), grid.n)


def parse_variant(name):
    """'tetra_cap30' -> ('tetra', 30.0); 'ramp' -> ('ramp', None)."""
    blend, _, cap = name.partition('_cap')
    return blend, (float(cap) if cap else None)


# --------------------------------------------------------------------------------------------------- colour step

def colour_step(out2020_nits, dt, dp, form):
    """Linear BT.2020 nits -> ICtCp -> (Ct, Cp) += (2 dT, dP) ('offsets') or *= exp2(scale) ('scale': `dt` holds the
    log2 scale, `dp` is unused) -> back, rescaled to the luminance before the step -> Display P3 limit."""
    out = np.asarray(out2020_nits, float)
    if form == 'offsets':
        moved = vj.shift_tp(out, np.asarray(dt, float), np.asarray(dp, float))
    elif form == 'scale':
        moved = vj.shift_tp(out, None, None, 2.0 ** np.asarray(dt, float))
    else:
        raise ValueError(form)
    return vj.limit(moved, 'P3')


def record_offsets(record, rgb):
    blend = BLEND_KEYS[record['offsetBlend']] if record.get('offsetBlend') else 'tetra'
    return offsets_at(record['dT'], record['dP'], rgb, blend)


def play(record, rgb, form, tone, level=LEVEL):
    """The full pipeline at a fixed curve state: decode -> x exp2(tone L) (rival i: v9's chroma step) -> v6's curve
    -> level -> BT.2020 nits at SDR white 203.30556 -> colour step (forms ii, iii)."""
    rgb = np.clip(np.asarray(rgb, float).reshape(-1, 3), 0, 1)
    d709 = trim.decode_v2(rgb)
    look = vj.Lookup(rgb, record['knots'])
    L = look(np.asarray(record['luminance'], float))
    if form == 'lut-v2-709':
        lin = vc.v9_trim(d709, L, look(np.asarray(record['chroma709'], float)), tone=tone)
    else:
        lin = d709 * (2.0 ** (tone * L))[:, None]
    y = lin @ trim.L709
    gain = vo.tone_expand(y, *CURVE_STATE) / np.maximum(y, 1e-12)
    out = (lin * (gain * level * WHITE)[:, None]) @ M709_2020.T
    if form == 'lut-v2-scale':
        return colour_step(out, look(np.asarray(record['chromaScaleICtCp'], float)), None, 'scale')
    if form == 'lut-v2-offsets':
        return colour_step(out, *record_offsets(record, rgb), 'offsets')
    return out


# --------------------------------------------------------------------------------------------------- data

def rss():
    return round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2 ** 30, 2)


def read_json(path):
    with open(path) as f:
        return json.load(f)


def sha256(path):
    with open(path, 'rb') as f:
        return hashlib.sha256(f.read()).hexdigest()


def pair_quality(root):
    """(sound Tune uploads, excluded = failed + unchecked, failed, sha256 of the record)."""
    path = f'{root}/{PAIR_QUALITY}'
    tune = read_json(path)['splits']['tune']
    failed, unchecked = list(tune['failed']), list(tune['unchecked'])
    sound = sorted(v for v in tune['uploads'] if v not in failed and v not in unchecked)
    return sound, sorted(failed + unchecked), failed, sha256(path)


def prepare(root, videos):
    data = vj.load(root, videos)
    grid = tr.Grid(KNOTS)
    for u in data.values():
        u.build(grid)
    return grid, data


def sums(data, train):
    return sum(data[v].stencil for v in train), sum(data[v].rhs for v in train)


def curve_gain(root, video, lum, rgb):
    """Per-pixel gain of v6's curve at each frame's steady state with this luminance table (v10_colour.load), aligned
    with the upload's rows (same frames, same row mask)."""
    loaded = vc.load(root, [video], {'luminance': lum})[video]
    assert len(loaded['rgb']) == len(rgb) and np.abs(loaded['rgb'] / 65535 - rgb).max() < 1e-6, video
    return loaded['gain'].astype(float)


def score_held(root, data, held, lum, level, tables):
    """Held-out colour (and luminance) of each table on the held-out upload, before and through the curve."""
    u = data[held]
    rgb = u.rgb.astype(float)
    d709 = trim.decode_v2(rgb) * PEAK
    d = d709 @ M709_2020.T
    info = vc.master_info(u.m.astype(float), d, rgb)
    s = info['score']
    assert np.array_equal(s, u.use)
    look = vj.Lookup(rgb, KNOTS)
    L = look(lum)
    luminance = float(np.mean(np.abs(u.t[s] - TONE * L[s] - level)))
    pre = d * (2.0 ** (TONE * L + level))[:, None]
    shipped = curve_gain(root, held, lum, rgb) * LEVEL * WHITE / PEAK
    curve = (d709 * (2.0 ** (TONE * L) * shipped)[:, None]) @ M709_2020.T
    variants, through = {}, {}
    for name, table in tables.items():
        if name == 'chroma709':
            out_pre = vj.apply_colour(('chroma', 'v9', '709'), {'chroma': table}, look, d709, L, level)
            out_curve = (vc.v9_trim(d709, L, look(table), tone=TONE) * shipped[:, None]) @ M709_2020.T
        elif name == 'scale':
            k = look(table)
            out_pre, out_curve = colour_step(pre, k, None, 'scale'), colour_step(curve, k, None, 'scale')
        else:
            blend = 'trilinear' if name == 'unconstrained' else parse_variant(name)[0]
            dt, dp = offsets_at(table[0], table[1], rgb, blend)
            out_pre, out_curve = colour_step(pre, dt, dp, 'offsets'), colour_step(curve, dt, dp, 'offsets')
        mm = vc.measure(out_pre, info)[s]
        variants[name] = {'colour': float(mm[:, vc.MI['colour']].mean()), 'lumOut': float(mm[:, vc.MI['lum']].mean())}
        through[name] = float(vc.measure(out_curve, info)[s][:, vc.MI['colour']].mean())
    return luminance, variants, through


# --------------------------------------------------------------------------------------------------- louo

def fold_path(out_dir, video):
    return f'{out_dir}/fold_{video}.json'


def read_fold(out_dir, video, header):
    path = fold_path(out_dir, video)
    if not os.path.exists(path):
        return None
    fold = read_json(path)
    if fold['header'] != header:
        raise SystemExit(f'{path}: header does not match this run ({fold["header"]} vs {header}); not deleting it')
    return fold


def write_json(path, document):
    tmp = path + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(document, f, indent=1, default=float)
    os.replace(tmp, path)


def fold_means(out_dir, sound, header):
    """Mean over the sound folds of each variant's held-out colour (only variants every fold has), and through the
    curve; None if a fold is missing."""
    folds = [read_fold(out_dir, v, header) for v in sound]
    if any(f is None for f in folds):
        return None
    names = set.intersection(*(set(f['variants']) for f in folds))
    means = {k: float(np.mean([f['variants'][k]['colour'] for f in folds])) for k in sorted(names)}
    curve = {k: float(np.mean([f['curve'][k] for f in folds])) for k in sorted(names)}
    return {'colour': means, 'curve': curve, 'luminance': float(np.mean([f['luminance'] for f in folds])),
            'lumOut': {k: float(np.mean([f['variants'][k]['lumOut'] for f in folds])) for k in sorted(names)},
            'folds': len(folds)}


def louo(root, out_dir, fallback=False):
    """One JSON per held-out sound Tune upload at out_dir/fold_<video>.json; a fold that already has every wanted
    variant is skipped. fallback=True adds the fallback variants the decision chain needs (from the base folds)."""
    sound, excluded, _, digest = pair_quality(root)
    header = {'sound': sound, 'pairQualitySHA256': digest, 'tone': TONE, 'curveLevel': LEVEL, 'knots': KNOTS}
    os.makedirs(out_dir, exist_ok=True)
    wanted = list(BASE_VARIANTS)
    if fallback:
        m = fold_means(out_dir, sound, header)
        if m is None or not set(BASE_VARIANTS) <= set(m['colour']):
            raise SystemExit('fallback variants need the base folds first: run louo without --variants')
        _, need = decide(m['colour'], m['curve'])
        if not need:
            print('no fallback variant needed', flush=True)
            return
        wanted += need
    todo = [v for v in sound if not (read_fold(out_dir, v, header) or {'variants': {}})['variants'].keys() >= set(wanted)]
    print(f'{len(sound)} sound Tune uploads (excluded {excluded}); variants {wanted}; {len(todo)} folds to run',
          flush=True)
    if not todo:
        return
    began = time.time()
    grid, data = prepare(root, sound)
    print(f'loaded {len(data)} uploads, {rss()} GB, {time.time() - began:.0f} s', flush=True)
    s_all, r_all = sums(data, sound)
    for i, held in enumerate(todo):
        t0 = time.time()
        train = [v for v in sound if v != held]
        assert held not in train
        s, r = s_all - data[held].stencil, r_all - data[held].rhs
        fold = read_fold(out_dir, held, header) or {'header': header, 'video': held, 'train': train, 'variants': {},
                                                    'curve': {}}
        if 'luminanceTable' in fold:
            lum, level = np.asarray(fold['luminanceTable'], float), fold['level']
        else:
            lum, shift = fit_luminance(grid, data, train, s, r)
            level = vj.lum_level(data, train, lum)
            fold.update({'luminanceTable': lum.tolist(), 'luminanceShift': shift, 'level': level})
        tables = {}
        for name in wanted:
            if name in fold['variants']:
                continue
            if name == 'chroma709':
                tables[name] = fit_chroma(grid, s, r, 'chroma')
            elif name == 'scale':
                tables[name] = fit_chroma(grid, s, r, 'chromaICtCp')
            elif name == 'unconstrained':
                tables[name] = fit_unconstrained(grid, data, train, s, r)
            else:
                tables[name] = fit_offsets(grid, data, train, *parse_variant(name))
        luminance, variants, through = score_held(root, data, held, lum, level, tables)
        fold['luminance'] = luminance
        fold['variants'].update(variants)
        fold['curve'].update(through)
        write_json(fold_path(out_dir, held), fold)
        print(f'  fold {held} ({i + 1}/{len(todo)}): ' + ' '.join(f'{k} {v["colour"]:.3f}' for k, v in variants.items())
              + ' | curve ' +' '.join(f'{k} {v:.3f}' for k, v in through.items())
              + f' | {time.time() - t0:.0f} s, {rss()} GB', flush=True)


# --------------------------------------------------------------------------------------------------- decisions

def decide(means, curve):
    """The constraint chain on fold means (held-out colour; `curve`: through the curve). Returns (decision, needed
    variants); while variants are needed the decision is partial."""
    d = {'unconstrained': means['unconstrained']}
    rise = {b: means[b] - means['unconstrained'] for b in ('tetra', 'ramp') if b in means}
    blend = None
    if rise['tetra'] <= RISE_MAX:
        blend = 'tetra'
    elif 'ramp' not in means or 'ramp_cap30' not in means:
        return d, ['ramp', 'ramp_cap30']
    elif rise['ramp'] <= RISE_MAX:
        blend = 'ramp'
    shown = blend or 'ramp'
    d['constraint1'] = {'variant': shown, 'colour': means[shown], 'rise': rise[shown], 'accepted': blend is not None,
                        'tetraRise': rise['tetra'], 'limit': RISE_MAX,
                        'greyRamp': f'1024-step grey ramp < {GREY_MAX} dE ITP: verified by check on the final record'}
    cap, chosen = None, None
    if blend is None:
        d['constraint2'] = {'cap': None, 'costPercent': None, 'accepted': None, 'note': 'form (iii) dropped'}
    else:
        cost30 = 100 * (means[f'{blend}_cap30'] - means[blend]) / means[blend]
        d['constraint2'] = {'cap': 30.0, 'costPercent': cost30, 'accepted': cost30 <= COST_MAX_PERCENT,
                            'limitPercent': COST_MAX_PERCENT, 'variant': f'{blend}_cap30'}
        cap = 30.0
        if cost30 > COST_MAX_PERCENT:
            if f'{blend}_cap40' not in means:
                return d, [f'{blend}_cap40']
            cost40 = 100 * (means[f'{blend}_cap40'] - means[blend]) / means[blend]
            cap = 40.0
            d['constraint2'].update({'cap': cap, 'cap40CostPercent': cost40, 'cap40Accepted': cost40 <= COST_MAX_PERCENT,
                                     'variant': f'{blend}_cap40',
                                     'note': 'cap 30 costs more than 1%; cap 40 kept and reported'})
        chosen = f'{blend}_cap{cap:g}'
    base = curve['chroma709']
    gain = {'scale': 1 - curve['scale'] / base, 'offsets': (1 - curve[chosen] / base) if chosen else None}
    accepted = {'scale': gain['scale'] >= GAIN_MIN['scale'],
                'offsets': (gain['offsets'] >= GAIN_MIN['offsets']) if chosen else False}
    d['constraint4'] = {'chroma709': base, 'scaleICtCp': curve['scale'], 'offsets': curve[chosen] if chosen else None,
                        'offsetsVariant': chosen, 'gainOverChroma709': gain, 'accepted': accepted,
                        'gainMin': GAIN_MIN, 'tone': TONE, 'level': LEVEL}
    d['forms'] = {
        'lut-v2-709': {'carried': True, 'reason': 'rival (i), always carried'},
        'lut-v2-scale': {'carried': accepted['scale'],
                         'reason': f'constraint 4: gain over (i) through the curve {gain["scale"]:.4f} '
                                   f'{">=" if accepted["scale"] else "<"} {GAIN_MIN["scale"]}'},
        'lut-v2-offsets': {'carried': bool(chosen) and accepted['offsets'],
                           'reason': ('constraint 1: neither blend within +0.06 of the unconstrained colour'
                                      if not chosen else
                                      f'constraint 4 ({chosen}): gain over (i) through the curve {gain["offsets"]:.4f} '
                                      f'{">=" if accepted["offsets"] else "<"} {GAIN_MIN["offsets"]}')}}
    d['offsetBlend'] = BLEND_NAMES[blend] if blend else None
    d['cap'] = cap
    return d, []


def summarise(root, out_dir):
    """Writes dataset/analysis/youtube-hlg-lut-v2-fit.json from the folds. Returns the document, or {'exit': code,
    'message': …} (2: folds missing, 3: unconstrained does not reproduce, 4: fallback folds needed) without writing."""
    sound, excluded, failed, digest = pair_quality(root)
    header = {'sound': sound, 'pairQualitySHA256': digest, 'tone': TONE, 'curveLevel': LEVEL, 'knots': KNOTS}
    m = fold_means(out_dir, sound, header)
    if m is None or not set(BASE_VARIANTS) <= set(m['colour']):
        return {'exit': 2, 'message': f'base folds missing under {out_dir}: run louo ROOT first'}
    unconstrained = m['colour']['unconstrained']
    reproduced = abs(unconstrained - UNCONSTRAINED_RECORDED) <= UNCONSTRAINED_TOLERANCE
    if not reproduced:
        return {'exit': 3, 'message': f'unconstrained held-out colour {unconstrained:.4f} does not reproduce '
                                      f'{UNCONSTRAINED_RECORDED} +- {UNCONSTRAINED_TOLERANCE}'}
    decision, need = decide(m['colour'], m['curve'])
    if need:
        return {'exit': 4, 'needs': need,
                'message': f'fallback variants {need} have no folds yet: run louo ROOT --variants fallback'}
    document = {'version': 'youtube-hlg-lut-v2-fit', 'split': 'tune', 'uploads': sound, 'excluded': excluded,
                'failed': failed, 'pairQualitySHA256': digest, 'folds': m['folds'],
                'unconstrainedRecorded': {'value': UNCONSTRAINED_RECORDED, 'tolerance': UNCONSTRAINED_TOLERANCE,
                                          'reproduced': reproduced,
                                          'source': 'v10-joint-table-v1.json rows."row7 | c L1 P3 clip", 31 scored'},
                **decision,
                'heldOut': {'luminance': m['luminance'], 'colour': m['colour'], 'lumOut': m['lumOut'],
                            'curveColour': m['curve']},
                'units': {'colour': '720 |(dT, dP)| (dE ITP colour part) of output vs master, code luma > 0.03, per '
                                    'upload then mean over the sound folds',
                          'luminance': 'mean |t - 0.95 L - level| (v10_table_refit), level from the fold\'s training'},
                'curve': {'tone': TONE, 'level': LEVEL, 'state': 'each frame\'s steady state (v10_colour.load)'}}
    write_json(f'{root}/{FIT_RECORD}', document)
    return document


# --------------------------------------------------------------------------------------------------- record

def make_record(grid, data, sound, excluded, fit, candidate, digest):
    """The youtube-hlg-lut-v2 record from all sound uploads; luminance and chroma709 from `candidate` when given,
    otherwise refitted (row 7; v1 recipe)."""
    n = grid.n
    s, r = sums(data, sound)
    if candidate is not None:
        luminance, shift = [float(x) for x in candidate['luminance']], float(candidate['luminanceShift'])
        chroma709 = [float(x) for x in candidate['chroma']]
    else:
        lum, shift = fit_luminance(grid, data, sound, s, r)
        luminance, chroma709 = lum.tolist(), fit_chroma(grid, s, r, 'chroma').tolist()
    scale = fit_chroma(grid, s, r, 'chromaICtCp')
    blend = BLEND_KEYS[fit['offsetBlend']] if fit.get('offsetBlend') else None
    if blend:
        dt, dp = fit_offsets(grid, data, sound, blend, fit['cap'])
    else:
        dt, dp = np.zeros(n ** 3), np.zeros(n ** 3)
    return {'version': VERSION, 'knots': n, 'layout': LAYOUT, 'luminanceShift': shift, 'luminance': luminance,
            'chroma709': chroma709, 'chromaScaleICtCp': scale.tolist(), 'dT': dt.tolist(), 'dP': dp.tolist(),
            'offsetBlend': fit.get('offsetBlend'), 'cap': fit.get('cap'),
            'constraints': {k: fit[k] for k in ('unconstrained', 'constraint1', 'constraint2', 'constraint4')},
            'ictcp': {'sdrWhiteNits': WHITE, 'T': 'Ct/2'}, 'uploads': list(sound), 'excluded': list(excluded),
            'pairQualitySHA256': digest, 'forms': fit['forms']}


def final(root):
    path = f'{root}/{FIT_RECORD}'
    if not os.path.exists(path):
        raise SystemExit(f'{path} missing: run summarise first')
    fit = read_json(path)
    sound, excluded, failed, digest = pair_quality(root)
    if fit['pairQualitySHA256'] != digest or fit['uploads'] != sound:
        raise SystemExit('the -fit.json was made from another pair-quality record; run louo and summarise again')
    candidate = read_json(f'{root}/{CANDIDATE}')
    use = failed == FAILED_EXPECTED and sorted(candidate['uploads']) == sound
    print(f'luminance and chroma709: {"from the candidate" if use else "refitted"}; '
          f'(iii) {fit["offsetBlend"]} cap {fit["cap"]}', flush=True)
    grid, data = prepare(root, sound)
    return make_record(grid, data, sound, excluded, fit, candidate if use else None, digest)


# --------------------------------------------------------------------------------------------------- checks

def near_white_knot(lum, tone):
    """v10_table_refit.near_white's knot sweep (luminance only, before the curve) at `tone`."""
    saved = tr.TONE
    tr.TONE = tone
    try:
        result = tr.near_white(np.asarray(lum, float))
    finally:
        tr.TONE = saved
    return result['worstNearWhiteFall'][f'tone {tone}']


def check(record, tone):
    """Constraint 3 (and the grey and cap checks) on a record at one tone, every form through the full pipeline."""
    tone = float(tone)
    forms = [f for f in FORMS if f != 'lut-v2-offsets' or record.get('offsetBlend')]
    grey = np.linspace(0, 1, 1024)[:, None].repeat(3, 1)
    out = {'tone': tone, 'level': LEVEL, 'nearWhiteKnot': near_white_knot(record['luminance'], tone),
           'nearWhiteOffKnot': {}, 'raysFromBlack': {}, 'greyRampColourMax': {}}
    with np.errstate(invalid='ignore', divide='ignore'):
        for form in forms:
            y_of = lambda rgb, form=form: play(record, rgb, form, tone) @ trim.L2020  # noqa: E731
            out['nearWhiteOffKnot'][form] = vj.near_white_full(y_of)
            out['raysFromBlack'][form] = vj.rays_full(y_of)
            gt, gp = vj.tp_of(play(record, grey, form, tone))
            out['greyRampColourMax'][form] = float((DE * np.hypot(gt, gp)).max())
    out['tableMaxShiftDE'] = float((DE * np.hypot(np.asarray(record['dT']), np.asarray(record['dP']))).max())
    out['passed'] = bool(out['nearWhiteKnot'] <= FALL_MAX
                         and all(v['worstFall'] <= FALL_MAX for v in out['nearWhiteOffKnot'].values())
                         and all(v <= FALL_MAX for v in out['raysFromBlack'].values())
                         and all(v < GREY_MAX for v in out['greyRampColourMax'].values())
                         and (record.get('cap') is None or out['tableMaxShiftDE'] <= record['cap'] + 1e-9))
    out['limits'] = {'fall': FALL_MAX, 'greyRampColour': GREY_MAX, 'cap': record.get('cap')}
    return out


def merge_check(path, result):
    """Merge one tone's check into FILE keyed by tone; other tones' entries are kept."""
    merged = read_json(path) if os.path.exists(path) else {}
    merged[str(result['tone'])] = result
    write_json(path, dict(sorted(merged.items())))
    return merged


# --------------------------------------------------------------------------------------------------- fixture

def fixture_inputs():
    """16 (input BT.2020 nits, SDR signal) pairs: decoded colours at the shipped level, plus colours outside P3."""
    rng = np.random.default_rng(20261116)
    signal = np.vstack([rng.uniform(0.1, 1, (12, 3)), [[0.9, 0.2, 0.15], [0.2, 0.85, 0.3], [0.15, 0.3, 0.9],
                                                       [0.5, 0.5, 0.5]]])
    nits = (trim.decode_v2(signal) @ M709_2020.T) * LEVEL * WHITE
    nits[12:15] = np.array([[300, 5, 2], [4, 400, 6], [3, 8, 150]], float)       # BT.2020 primaries, outside P3
    return nits, signal


def swift_fixture(record):
    nits, signal = fixture_inputs()
    look = vj.Lookup(signal, record['knots'])
    rows = {'lutV2ScaleColourStep': colour_step(nits, look(np.asarray(record['chromaScaleICtCp'])), None, 'scale')}
    if record.get('offsetBlend'):
        rows['lutV2OffsetsColourStep'] = colour_step(nits, *record_offsets(record, signal), 'offsets')
    v = lambda x: 'SIMD3<Double>(' + ', '.join(f'{c:.17g}' for c in x) + ')'  # noqa: E731
    lines = [f'// Generated by dataset/analysis/fit_youtube_lut_v2.py fixture from {record["version"]} '
             f'(offsetBlend {record.get("offsetBlend")}, cap {record.get("cap")}).',
             '// (input linear BT.2020 nits, SDR R\'G\'B\' signal, expected output linear BT.2020 nits): the colour step '
             f'at SDR white {WHITE} nits, then the Display P3 limit.']
    for name, expected in rows.items():
        lines.append(f'static let {name}: [(input: SIMD3<Double>, signal: SIMD3<Double>, expected: SIMD3<Double>)] = [')
        lines += [f'    ({v(a)}, {v(b)}, {v(c)}),' for a, b, c in zip(nits, signal, expected)]
        lines.append(']')
    return '\n'.join(lines) + '\n'


# --------------------------------------------------------------------------------------------------- main

def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    p.add_argument('command', choices=('louo', 'summarise', 'final', 'check', 'fixture'))
    p.add_argument('root')
    p.add_argument('record', nargs='?')
    p.add_argument('--variants', choices=('base', 'fallback'), default='base')
    p.add_argument('--tone', type=float)
    p.add_argument('--out')
    p.add_argument('--louo-dir')
    a = p.parse_args(argv)
    root = os.path.abspath(a.root)
    out_dir = a.louo_dir or f'{root}/{LOUO_DIR}'
    if a.command == 'louo':
        louo(root, out_dir, fallback=a.variants == 'fallback')
    elif a.command == 'summarise':
        result = summarise(root, out_dir)
        if 'exit' in result:
            print(result['message'], flush=True)
            sys.exit(result['exit'])
        print(json.dumps({k: result[k] for k in ('unconstrained', 'constraint1', 'constraint2', 'constraint4', 'forms',
                                                 'offsetBlend', 'cap')}, indent=1, default=float))
    elif a.command == 'final':
        record = final(root)
        write_json(f'{root}/{RECORD}', record)
        print(f'written {RECORD}', flush=True)
    else:
        if not a.record:
            p.error(f'{a.command} needs RECORD')
        record = read_json(a.record)
        if a.command == 'fixture':
            sys.stdout.write(swift_fixture(record))
        else:
            if a.tone is None:
                p.error('check needs --tone')
            result = check(record, a.tone)
            if a.out:
                merge_check(a.out, result)
            print(json.dumps(result, indent=1, default=float))


if __name__ == '__main__':
    main()
