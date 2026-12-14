"""Two-pass shot analysis: reference model of the causal scene control used now
and of zero-phase, shot-bounded alternatives that an offline pass 1 makes possible.

Everything here works on per-frame statistics written by ``pass1_dump.py``; no
pixels are rendered. What a parameter track does to the picture is measured on
the V4 tone curve (``toneExpand`` with ``toneCurveRevision == 2`` in
SDRToHDR.metal), which is where the scene state enters for calibrated-v10
(v6's curve values) and calibrated-v5.

Ported from Sources/HDRCore/HDRConfiguration.swift (HDRSceneStatistics,
HDRTemporalControlState) and HDRProcessor.swift (updateAutomatic):
- 16x9 point samples, linear light by the BT.709 inverse of normalised luma
  (the calibration proxy's convention; the GPU estimator linearises RGB and,
  under the YouTube decode, with the YouTube transfer: an approximation here),
- linear64 histogram percentiles, the 16-bit quantised mean,
- alpha = 1 - exp(-dt / tau), tau = (1/60) / -ln(1 - stability),
- a cut when |log2(mean_t / mean_{t-1})| > 1.25 snaps the state,
- the frame is rendered with the state committed from earlier frames (the
  estimator's result for frame t arrives after frame t is encoded).
"""
from dataclasses import dataclass

import numpy as np

# ---------------------------------------------------------------- presets

@dataclass(frozen=True)
class Preset:
    name: str
    paper_white: float
    peak: float
    highlight: float
    contrast: float
    shadow_protection: float
    stability: float

    @property
    def peak_ratio(self):
        return self.peak / self.paper_white


# calibrated-v10-youtube = calibratedV6YouTube's curve values + decode LUT/level
V10 = Preset("calibrated-v10", 203.30556, 1121.3187, 0.03439131, 0.29470345, 0.5066481, 0.81007504)
V5 = Preset("calibrated-v5", 203.30556, 1408.8245, 0.86, 0.8019736, 0.7381159, 0.48427606)

# ---------------------------------------------------------------- statistics

def luma_code_to_linear(code):
    """8-bit limited-range Y' code -> linear light (BT.709 inverse)."""
    s = np.clip((np.asarray(code, np.float64) - 16.0) / 219.0, 0.0, 1.0)
    return np.where(s < 0.081, s / 4.5, ((s + 0.099) / 1.099) ** (1 / 0.45))


QUANTILES = (0.01, 0.05, 0.10, 0.25, 0.50, 0.90, 0.99)


def stats_linear64(lin):
    """Rows of linear samples -> (n, 7) percentiles and (n,) mean, as production."""
    lin = np.asarray(lin, np.float64).reshape(len(lin), -1)
    clamped = np.clip(lin, 0, 0.999999)
    bins = np.minimum((clamped * 64).astype(int), 63)
    counts = np.zeros((len(lin), 64), np.int64)
    rows = np.repeat(np.arange(len(lin)), lin.shape[1])
    np.add.at(counts, (rows, bins.ravel()), 1)
    cum = np.cumsum(counts, axis=1)
    total = cum[:, -1]
    q = np.empty((len(lin), len(QUANTILES)))
    for j, f in enumerate(QUANTILES):
        target = np.maximum(1, (total * f).astype(np.int64))
        idx = np.argmax(cum >= target[:, None], axis=1)
        q[:, j] = (idx + 0.5) / 64
    s = np.floor(np.clip(lin, 0, 1) * 65535 + 0.5).sum(axis=1)
    mean = np.clip(s / lin.shape[1] / 65535, 0.001, 1)
    return q, mean


def stats_from_histogram(hist, gains=None):
    """Full-frame statistics from a 256-bin Y' code histogram per frame
    (pass 1 can afford every pixel). ``gains``: optional per-frame linear-light
    gain, used to lay photometric events onto real frames."""
    hist = np.asarray(hist, np.float64)
    n = len(hist)
    lin = np.broadcast_to(luma_code_to_linear(np.arange(256)), (n, 256))
    if gains is not None:
        lin = np.clip(lin * np.asarray(gains, np.float64)[:, None], 0, 1)
    bins = np.minimum((np.clip(lin, 0, 0.999999) * 64).astype(int), 63)
    counts = np.zeros((n, 64))
    rows = np.repeat(np.arange(n), 256)
    np.add.at(counts, (rows, bins.ravel()), hist.ravel())
    cum = np.cumsum(counts, axis=1)
    total = cum[:, -1]
    q = np.empty((n, len(QUANTILES)))
    for j, f in enumerate(QUANTILES):
        target = np.maximum(1, np.floor(total * f))
        idx = np.argmax(cum >= target[:, None], axis=1)
        q[:, j] = (idx + 0.5) / 64
    mean = np.clip((hist * lin).sum(axis=1) / total, 0.001, 1)
    return q, mean


def shadow_targets(q):
    """(n,7) percentiles -> shadowFloor, shadowTop targets."""
    p05, p10, p25 = q[:, 1], q[:, 2], q[:, 3]
    floor = np.clip(p05, 0.001, 0.20)
    cand = np.maximum(p10 + 0.5 * (p25 - p10), floor + 0.025)
    top = np.minimum(np.maximum(cand, floor + 0.025), 0.60)
    return floor, top


def adaptation_of(mean):
    return np.clip(0.94 + 0.12 * (0.5 - mean), 0.90, 1.06)


@dataclass
class Targets:
    """Per-frame instantaneous targets of one statistics source."""
    mean: np.ndarray
    floor: np.ndarray
    top: np.ndarray

    @classmethod
    def from_histogram(cls, hist, gains=None):
        q, mean = stats_from_histogram(hist, gains)
        floor, top = shadow_targets(q)
        return cls(mean, floor, top)

    @classmethod
    def from_linear(cls, lin):
        q, mean = stats_linear64(lin)
        floor, top = shadow_targets(q)
        return cls(mean, floor, top)


@dataclass
class Track:
    """Parameters the renderer sees for each frame."""
    adapt: np.ndarray
    floor: np.ndarray
    top: np.ndarray
    valid: np.ndarray

# ---------------------------------------------------------------- causal model (now)

def tau_of(stability, documented=False):
    """HDRTemporalControlState.timeConstantSeconds. As written in Swift,
    tau = (1/60) / -ln(1 - stability), so a 60 Hz frame moves the state by
    alpha = stability: higher stability adapts faster. ``documented=True``
    gives the reading the name and the frame-count fallback in causalBlend
    imply (alpha = 1 - stability per 60 Hz frame), for comparison only."""
    keep = min(max(stability if documented else 1 - stability, 0), 1)
    if keep <= 0:
        return 1e6
    return max((1 / 60) / -np.log(max(keep, 1e-6)), 1e-6)


def causal_track(t: Targets, stability, fps, delay=1, documented_alpha=False):
    """HDRTemporalControlState driven by HDRProcessor.updateAutomatic.

    delay=1: frame i is rendered with the state after frames < i (production).
    delay=0: the same filter fed the frame's own statistics (a pass 1 removes
    the estimator's one-frame wait without any look-ahead).
    """
    n = len(t.mean)
    alpha = 1 - np.exp(-(1 / fps) / tau_of(stability, documented_alpha))
    st_mean = st_floor = st_top = None
    prev_target = None
    committed = []  # state after processing frame i
    for i in range(n):
        target = t.mean[i]
        cut = prev_target is None or abs(np.log2(max(target, 1e-3) / max(prev_target, 1e-3))) > 1.25
        prev_target = target
        if cut or st_mean is None:
            st_mean, st_floor, st_top = target, t.floor[i], t.top[i]
        else:
            st_mean += alpha * (target - st_mean)
            st_floor += alpha * (t.floor[i] - st_floor)
            st_top += alpha * (t.top[i] - st_top)
        st_top = max(st_top, st_floor + 0.025)
        committed.append((st_mean, st_floor, st_top))
    adapt = np.ones(n)
    floor = np.full(n, 0.01)
    top = np.full(n, 0.1125)
    valid = np.zeros(n, bool)
    for i in range(n):
        j = i - delay
        if j >= 0:
            m, f, tp = committed[j]
            adapt[i], floor[i], top[i], valid[i] = adaptation_of(m), f, tp, True
    return Track(adapt, floor, top, valid)

# ---------------------------------------------------------------- pass-1 cut detection

def coarse_cells(cells, factor=4):
    """16-px cell means -> 64-px cell means (33x60 at 4K)."""
    c = np.asarray(cells, np.float32)
    h, w = (c.shape[-2] // factor) * factor, (c.shape[-1] // factor) * factor
    c = c[..., :h, :w]
    return c.reshape(*c.shape[:-2], h // factor, factor, w // factor, factor).mean(axis=(-3, -1))


def affine_changed_share(prev, cur, thresh=3.0, radius=1, gain_range=(0.0, 4.0)):
    """scene-cut-study's 'affine' test on coarse cell means, made tolerant of
    motion: fit one frame-wide gain and offset from prev to cur (two passes,
    worst fifth of the cells left out), then each cell takes its best match
    among prev's cells shifted by up to ``radius`` cells. Returns the share of
    cells the fit does not explain (> thresh codes) and the fitted gain; a
    gain near 0 means the fit found no relation between the two pictures."""
    a = prev.astype(np.float64)
    b = cur.astype(np.float64)
    A, B = a.ravel(), b.ravel()
    keep = np.ones(A.size, bool)
    g, o = 1.0, 0.0
    for _ in range(2):
        M = np.stack([A[keep], np.ones(keep.sum())], axis=1)
        sol, *_ = np.linalg.lstsq(M, B[keep], rcond=None)
        g, o = float(np.clip(sol[0], *gain_range)), float(sol[1])
        res = np.abs(B - (g * A + o))
        keep = res <= np.quantile(res, 0.8)
    pa = np.pad(a, radius, mode="edge")
    H, W = b.shape
    best = np.full(b.shape, np.inf)
    for dy in range(-radius, radius + 1):
        for dx in range(-radius, radius + 1):
            sh = pa[radius + dy:radius + dy + H, radius + dx:radius + dx + W]
            best = np.minimum(best, np.abs(b - (g * sh + o)))
    return float((best > thresh).mean()), g


def is_new_picture(prev, cur, mean_prev, mean_cur, share=0.5, max_gain=0.3):
    s, g = affine_changed_share(prev, cur)
    ratio_cut = abs(np.log2(max(mean_cur, 1e-3) / max(mean_prev, 1e-3))) > 1.25
    return (s > share and g < max_gain) or ratio_cut, s, g


def detect_cuts(cells, means, confirm=3):
    """Pass-1 cut frames (first frame of each new shot; frame 0 excluded).

    A frame starts a new shot when the motion-tolerant affine test leaves over
    half the coarse cells unexplained and its gain shows no relation to the
    last picture, or when the frame mean jumps by more than 1.25 stops (the
    production rule, which catches a cut to a flat black frame). ``confirm``:
    if one of the next n frames is not a new picture against the frame before
    the restart, it is undone with every restart up to that frame (flash,
    lightning). Pass 1 has the future, so this costs no delay.
    """
    c = coarse_cells(cells)
    n = len(c)
    flags = np.zeros(n, bool)
    shares = np.zeros(n)
    gains = np.ones(n)
    for i in range(1, n):
        flags[i], shares[i], gains[i] = is_new_picture(c[i - 1], c[i], means[i - 1], means[i])
    cuts, skip_until = [], -1
    for i in np.where(flags)[0]:
        if i <= skip_until:
            continue
        undone_at = None
        for k in range(1, confirm + 1):
            j = i + k
            if j >= n:
                break
            if not is_new_picture(c[i - 1], c[j], means[i - 1], means[j])[0]:
                undone_at = j
                break
        if undone_at is None:
            cuts.append(int(i))
        else:
            skip_until = undone_at
    return np.array(cuts, int), shares, gains


def shots_from_cuts(n, cuts):
    edges = [0] + [int(c) for c in cuts] + [n]
    return [(edges[k], edges[k + 1]) for k in range(len(edges) - 1) if edges[k + 1] > edges[k]]

# ---------------------------------------------------------------- zero-phase smoothing

def _smooth_segment(x, sigma_frames, range_key=None, sigma_range=None):
    n = len(x)
    if n == 1 or sigma_frames <= 0:
        return x.copy()
    r = int(np.ceil(3 * sigma_frames))
    out = np.empty(n)
    for i in range(n):
        lo, hi = max(0, i - r), min(n, i + r + 1)
        d = np.arange(lo, hi) - i
        w = np.exp(-0.5 * (d / sigma_frames) ** 2)
        if range_key is not None:
            w = w * np.exp(-0.5 * ((range_key[lo:hi] - range_key[i]) / sigma_range) ** 2)
        out[i] = (w * x[lo:hi]).sum() / w.sum()
    return out


def two_pass_track(t: Targets, shots, fps, sigma_seconds=0.25, bilateral_stops=None):
    """Shot-bounded, zero-phase Gaussian smoothing of the targets.

    bilateral_stops: if set, neighbours are also weighted by how close their
    log2 frame mean is (sigma in stops), so a fade or a flash inside a shot is
    followed rather than smeared ahead of time.
    """
    n = len(t.mean)
    sig = sigma_seconds * fps
    out = {k: np.empty(n) for k in ("mean", "floor", "top")}
    key = np.log2(np.maximum(t.mean, 1e-3))
    for a, b in shots:
        for k in out:
            src = getattr(t, k)[a:b]
            out[k][a:b] = _smooth_segment(
                src, sig, key[a:b] if bilateral_stops else None, bilateral_stops)
    top = np.maximum(out["top"], out["floor"] + 0.025)
    return Track(adaptation_of(out["mean"]), out["floor"], top, np.ones(n, bool))


def shot_constant_track(t: Targets, shots):
    n = len(t.mean)
    m, f, tp = np.empty(n), np.empty(n), np.empty(n)
    for a, b in shots:
        m[a:b] = np.median(t.mean[a:b])
        f[a:b] = np.median(t.floor[a:b])
        tp[a:b] = np.median(t.top[a:b])
    return Track(adaptation_of(m), f, np.maximum(tp, f + 0.025), np.ones(n, bool))

# ---------------------------------------------------------------- tone curve (V4)

def smoothstep(e0, e1, v):
    t = np.clip((v - e0) / np.maximum(e1 - e0, 1e-6), 0, 1)
    return t * t * (3 - 2 * t)


Y_GRID = np.geomspace(0.005, 1.0, 48)


def tone_expand_v4(y, preset: Preset, adapt, floor, top, valid):
    """SDRToHDR.metal toneExpand, toneCurveRevision 2. Broadcasts over frames
    (first axis of adapt/floor/top/valid) and y (last axis)."""
    y = np.clip(y, 0, 1)
    adapt = np.asarray(adapt)[..., None]
    fl = np.where(np.asarray(valid)[..., None], np.clip(np.asarray(floor)[..., None], 0.001, 0.20), 0.01)
    tp = np.where(np.asarray(valid)[..., None], np.maximum(np.asarray(top)[..., None], fl + 0.025), 0.1125)
    tp = np.minimum(tp, 0.60)
    shoulder_start = 0.68 - 0.20 * np.clip(preset.contrast, 0, 1)
    t = smoothstep(shoulder_start, 1.0, y)
    shoulder = t * t * (3 - 2 * t)
    strength = np.clip(preset.highlight * adapt, 0, 1)
    shadow_w = 1 - smoothstep(fl, tp, y)
    low_mid = (preset.peak_ratio - 1) * strength * 0.08 * smoothstep(fl, tp, y) * y
    shoulder_exp = (preset.peak_ratio - 1) * strength * shoulder * y
    protection = 1 - 0.90 * np.clip(preset.shadow_protection, 0, 1) * shadow_w
    expanded = y + (low_mid + shoulder_exp) * protection
    return np.clip(expanded, y, preset.peak_ratio)


def curve_log2(track: Track, preset: Preset, y=Y_GRID):
    """(frames, len(y)) log2 output luminance of the track's curves."""
    return np.log2(tone_expand_v4(y[None, :], preset, track.adapt, track.floor, track.top, track.valid))

# ---------------------------------------------------------------- metrics

def frame_step(curves):
    """Largest |change| over the curve grid between consecutive frames (stops)."""
    d = np.abs(np.diff(curves, axis=0)).max(axis=1)
    return np.concatenate([[0.0], d])


def pumping(curves, cuts, n, guard=3):
    """Frame-to-frame curve change inside shots, cut frames and the next
    ``guard`` frames excluded; returns mean and p99 in millistops and the share
    of frames whose change exceeds 5 and 10 millistops."""
    step = frame_step(curves)
    mask = np.ones(n, bool)
    mask[0] = False
    for c in cuts:
        mask[c:c + guard + 1] = False
    s = step[mask] * 1000
    return {
        "mean_mstops": float(s.mean()), "p99_mstops": float(np.percentile(s, 99)),
        "max_mstops": float(s.max()),
        "share_over_5": float((s > 5).mean()), "share_over_10": float((s > 10).mean()),
    }


def cut_error(curves, ref_curves, cuts, n, frames_after=6, tol=0.01):
    """At each cut c, the curve's distance (stops, max over the grid) from the
    new shot's settled reference curve for frames c..c+frames_after-1; counts
    frames over ``tol`` (wrong-frame count) and the error on the cut frame."""
    first, wrong, total = [], [], []
    for c in cuts:
        hi = min(n, c + frames_after)
        e = np.abs(curves[c:hi] - ref_curves[c:hi]).max(axis=1)
        first.append(float(e[0]))
        wrong.append(int((e > tol).sum()))
        total.append(float(e.sum()))
    return {
        "cuts": len(cuts),
        "mean_error_on_cut_frame_mstops": float(np.mean(first) * 1000) if first else 0.0,
        "max_error_on_cut_frame_mstops": float(np.max(first) * 1000) if first else 0.0,
        "mean_wrong_frames": float(np.mean(wrong)) if wrong else 0.0,
        "mean_summed_error_mstops": float(np.mean(total) * 1000) if total else 0.0,
    }
