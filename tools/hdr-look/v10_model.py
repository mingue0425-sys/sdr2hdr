"""A numpy port of calibrated-v10-youtube's per-pixel path and of the player's presentation step.

Engine (Sources/HDRCore/Shaders/SDRToHDR.metal, transformSignalRGB with perceptualImpact 0, no guidance, no area,
skin or broad-surface terms; every one of those is 0 in the preset):
  R'G'B' code (BT.709) -> youtube-hlg-v2 decode (dataset/analysis/fit_youtube_trim.decode_v2)
  -> x exp2(tone x L), L = youtube-hlg-lut-v2 luminance, trilinear 17^3 (youtubeTrim, table 4)
  -> sceneRelativeV4 toneExpand on BT.709 luminance with v6's curve values (temporal adaptation and scene shadow band
     as given, default the steady state of the frame's own 16x9 proxy, as in dataset/analysis/v10_onscreen.py)
  -> x youtubeOutputLevel -> saturation compensation -> BT.709 to BT.2020
  -> colour step: ICtCp (Ct, Cp) += (2 dT, dP), tetrahedral 17^3, rescaled to the luminance it had, Display P3 limit
  -> gamutCompress at level x min(peakRatio, masteringHeadroom) -> clamp.
Output: relative linear BT.2020, 1.0 = SDR white = 203.30556 nits.

Presentation (Sources/HDRPlayer/Shaders/Presentation.metal, mapDirectEDR): luminance above 1 is squeezed from the
preset's presentation peak (HDRConfiguration.effectivePresentationPeak = level x headroom x youtubePeakScale) into the
display's current EDR headroom H with a hyperbolic shoulder; chroma that would pass H is pulled toward neutral.

Not bit-exact (float64 here, float32 on the GPU, trilinear/tetrahedral reads in numpy); checks in test_hdr_look.py:
SDR white -> 5.17x and the 65^3 peak 5.377x near (1, 1, 0.75), the figures HDRConfiguration.calibratedV10YouTube
documents.
"""
import json
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
sys.path.insert(0, os.path.join(ROOT, 'dataset', 'analysis'))
import fit_youtube_trim as trim  # noqa: E402

WHITE = 203.30556
# calibratedV6YouTube's curve and calibratedV10YouTube's trim (HDRConfiguration.swift).
V10 = dict(paper=203.30556, peak=1121.3187, highlight=0.03439131, contrast=0.29470345, satcomp=0.16810873,
           shadow=0.5066481, headroom=1.177778, level=6.933975, tone=1.0, chroma=1.0, peak_scale=0.659)
L709 = np.array([0.2126, 0.7152, 0.0722])
L2020 = np.array([0.2627, 0.6780, 0.0593])
M709_2020 = np.array([[0.6274040, 0.3292820, 0.0433136], [0.0690970, 0.9195400, 0.0113612],
                      [0.0163916, 0.0880132, 0.8955950]])
M2020_P3 = np.array([[1.34357825, -0.282179671, -0.0613985821], [-0.0652974528, 1.07578792, -0.0104904631],
                     [0.00282178726, -0.0195984945, 1.01677671]])
MP3_2020 = np.array([[0.753833034, 0.198597369, 0.0475695966], [0.045743849, 0.94177722, 0.0124789312],
                     [-0.00121034035, 0.0176017173, 0.983608623]])
P3_LUMA = np.array([0.228974495, 0.691740266, 0.0792852397])
LMS_FROM_2020 = np.array([[1688, 2146, 262], [683, 2951, 462], [99, 309, 3688]]) / 4096.0
LMS_TO_2020 = np.linalg.inv(LMS_FROM_2020)
ITP_FROM_LMS = np.array([[2048, 2048, 0], [6610, -13613, 7003], [17933, -17390, -543]]) / 4096.0
LMS_FROM_ITP = np.linalg.inv(ITP_FROM_LMS)

_LUT = None


def lut():
    global _LUT
    if _LUT is None:
        d = json.load(open(os.path.join(ROOT, 'dataset', 'analysis', 'youtube-hlg-lut-v2.json')))
        n = d['knots']
        _LUT = dict(n=n, L=np.asarray(d['luminance'], float).reshape(n, n, n),
                    off=np.stack([np.asarray(d['dT'], float), np.asarray(d['dP'], float)], -1).reshape(n, n, n, 2))
    return _LUT


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / max(e1 - e0, 1e-6), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def trilinear(table, s):
    """table[r, g, b, ...] at codes s (..., 3) in 0...1 (youtubeTrimLUTV2Trilinear)."""
    n = table.shape[0]
    q = np.clip(s, 0, 1) * (n - 1)
    i = np.minimum(q.astype(int), n - 2)
    t = q - i
    r, g, b = i[..., 0], i[..., 1], i[..., 2]
    tr, tg, tb = (t[..., k] for k in range(3))
    extra = (slice(None),) * 0
    if table.ndim == 4:
        tr, tg, tb = tr[..., None], tg[..., None], tb[..., None]

    def at(dr, dg, db):
        return table[r + dr, g + dg, b + db]
    c00 = at(0, 0, 0) * (1 - tb) + at(0, 0, 1) * tb
    c01 = at(0, 1, 0) * (1 - tb) + at(0, 1, 1) * tb
    c10 = at(1, 0, 0) * (1 - tb) + at(1, 0, 1) * tb
    c11 = at(1, 1, 0) * (1 - tb) + at(1, 1, 1) * tb
    del extra
    return (c00 * (1 - tg) + c01 * tg) * (1 - tr) + (c10 * (1 - tg) + c11 * tg) * tr


def tetrahedral(table, s):
    """Freudenthal tetrahedral read of table[r, g, b, k] (youtubeTrimLUTV2Tetrahedral); ties keep r, g, b order."""
    n = table.shape[0]
    q = np.clip(s, 0, 1) * (n - 1)
    i = np.minimum(q.astype(int), n - 2)
    t = q - i
    # stable descending sort of the fractions: ties keep the order r, g, b
    order = np.argsort(-t, axis=-1, kind='stable')
    f = np.take_along_axis(t, order, -1)
    unit = np.eye(3, dtype=int)[order]                # (..., 3 steps, 3 axes)
    base = i
    first = base + unit[..., 0, :]
    second = first + unit[..., 1, :]
    top = base + 1

    def at(ix):
        return table[ix[..., 0], ix[..., 1], ix[..., 2]]
    fa, fb, fc = (f[..., k:k + 1] for k in range(3))
    return at(base) * (1 - fa) + at(first) * (fa - fb) + at(second) * (fb - fc) + at(top) * fc


def pq_encode(y):
    m1, m2, c1, c2, c3 = 2610 / 16384, 2523 / 32, 3424 / 4096, 2413 / 128, 2392 / 128
    p = np.clip(y, 0, 1) ** m1
    return ((c1 + c2 * p) / (1 + c3 * p)) ** m2


def pq_decode(e):
    m1, m2, c1, c2, c3 = 2610 / 16384, 2523 / 32, 3424 / 4096, 2413 / 128, 2392 / 128
    p = np.clip(e, 0, 1) ** (1 / m2)
    return (np.maximum(p - c1, 0) / np.maximum(c2 - c3 * p, 1e-6)) ** (1 / m1)


def ictcp(nits2020):
    """BT.2100 ICtCp (PQ) of linear BT.2020 nits."""
    lms = np.maximum(nits2020, 0) @ LMS_FROM_2020.T
    return pq_encode(lms / 10000.0) @ ITP_FROM_LMS.T


def ictcp_inverse(itp):
    return (pq_decode(itp @ LMS_FROM_ITP.T) * 10000.0) @ LMS_TO_2020.T


def limit_p3(rgb2020):
    p3 = rgb2020 @ M2020_P3.T
    low = p3.min(-1, keepdims=True)
    y = p3 @ P3_LUMA
    y = y[..., None]
    scale = np.where(y > 0, np.clip(y / np.maximum(y - low, 1e-12), 0, 1), 1.0)
    limited = np.maximum(y + (p3 - y) * scale, 0) @ MP3_2020.T
    return np.where(low < 0, limited, rgb2020)


def gamut_compress(rgb, peak):
    lum = np.maximum(rgb @ L2020, 0)[..., None]
    lo, hi = rgb.min(-1, keepdims=True), rgb.max(-1, keepdims=True)
    scale = np.ones_like(lum)
    neg = (lo < 0) & (lum > 0)
    scale = np.where(neg, np.minimum(scale, lum / np.maximum(lum - lo, 1e-6)), scale)
    over = (hi > peak) & (hi > lum)
    scale = np.where(over, np.minimum(scale, np.maximum(peak - lum, 0) / np.maximum(hi - lum, 1e-6)), scale)
    return lum + (rgb - lum) * np.clip(scale, 0, 1)


def tone_expand(y, p, adaptation=1.0, floor=0.01, top=0.1125):
    """sceneRelativeV4 toneExpand (toneCurveRevision 2)."""
    y = np.clip(y, 0, 1)
    peak_ratio = p['peak'] / p['paper']
    start = 0.68 - 0.20 * min(max(p['contrast'], 0), 1)
    t = smoothstep(start, 1.0, y)
    shoulder = t * t * (3 - 2 * t)
    strength = min(max(p['highlight'] * adaptation, 0), 1)
    floor = min(max(floor, 0.001), 0.20)
    top = min(max(top, floor + 0.025), 0.60)
    transition = smoothstep(floor, top, y)
    low_mid = (peak_ratio - 1) * strength * 0.08 * transition * y
    sh = (peak_ratio - 1) * strength * shoulder * y
    prot = 1 - 0.90 * min(max(p['shadow'], 0), 1) * (1 - transition)
    return np.clip(y + (low_mid + sh) * prot, y, peak_ratio)


def proxy_state(lum709):
    """Steady state of the temporal estimate and the scene shadow band for one static frame (v10_onscreen.proxy_state)."""
    h, w = lum709.shape
    xs = np.minimum((np.arange(16) * w + w // 2) // 16, w - 1)
    ys = np.minimum((np.arange(9) * h + h // 2) // 9, h - 1)
    samples = np.clip(lum709[np.ix_(ys, xs)].ravel(), 0, 1)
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


def output_ceiling(p=V10):
    return min(p['peak'] / p['paper'], p['headroom']) * p['level']


def presentation_peak(p=V10):
    return output_ceiling(p) * p['peak_scale']


def skin_weight(s):
    """skinHighlightWeight (SDRToHDR.metal) of clamped R'G'B' codes."""
    s = np.clip(s, 0, 1)
    r, g, b = s[..., 0], s[..., 1], s[..., 2]
    high = np.maximum(r, g)
    rng = high - s.min(-1)
    ok = ~((b > r) & (b > g)) & (rng > 1e-5) & (high > 1e-5)
    rs = np.maximum(rng, 1e-5)
    hue = np.where(r >= g, 60 * (g - b) / rs, 120 + 60 * (b - r) / rs)
    sat = rng / np.maximum(high, 1e-5)
    hw = smoothstep(-35, -20, hue) * (1 - smoothstep(76, 86, hue))
    sw = smoothstep(0.025, 0.06, sat) * (1 - smoothstep(0.40, 0.55, sat))
    yl = 1 + ((1 - smoothstep(0.22, 0.32, sat)) - 1) * smoothstep(58, 66, hue)
    return np.where(ok, hw * sw * yl, 0.0)


def _pad_read(a, dy, dx):
    h, w = a.shape
    ys = np.clip(np.arange(h) + dy, 0, h - 1)
    xs = np.clip(np.arange(w) + dx, 0, w - 1)
    return a[np.ix_(ys, xs)]


def area_mask(signal, p=V10, impact=0.0, rows=68):
    """Bright-area mask (highlightAreaCoverage -> Mean 5x5 -> Max 7x7 -> Tent 3x3), bilinear back to the frame."""
    h, w = signal.shape[:2]
    mh = min(rows, h)
    mw = min(max(int(round(mh * w / h)), min(16, w)), 256)
    cy, cx = np.meshgrid(np.arange(mh), np.arange(mw), indexing='ij')
    total = np.zeros((mh, mw))
    s = np.clip(signal, 0, 1)
    for py in range(4):
        for px in range(4):
            x = np.minimum(((cx + (px + 0.5) / 4) * w / mw).astype(int), w - 1)
            y = np.minimum(((cy + (py + 0.5) / 4) * h / mh).astype(int), h - 1)
            sig = s[y, x]
            lin = trim.decode_v2(sig) * (2.0 ** (p['tone'] * trilinear(lut()['L'], sig)))[..., None]
            lum = np.maximum(lin @ L709, 0)
            if impact > 0:
                lum = lum + (np.clip(lum * p['level'] * 0.85, 0, 1) - lum) * min(impact, 1)
            start = 0.68 - 0.20 * min(max(p['contrast'], 0), 1)
            span = 1 - start
            total += smoothstep(start + 0.25 * span, start + 0.60 * span, lum)
    m = total / 16
    m = sum(_pad_read(m, dy, dx) for dy in range(-2, 3) for dx in range(-2, 3)) / 25
    m = np.max(np.stack([_pad_read(m, dy, dx) for dy in range(-3, 4) for dx in range(-3, 4)]), 0)
    m = sum(_pad_read(m, dy, dx) * (2 - abs(dx)) * (2 - abs(dy)) for dy in range(-1, 2) for dx in range(-1, 2)) / 16
    # bilinear sample at pixel centres (clamp to edge)
    fy = np.clip((np.arange(h) + 0.5) / h * mh - 0.5, 0, mh - 1)
    fx = np.clip((np.arange(w) + 0.5) / w * mw - 0.5, 0, mw - 1)
    y0, x0 = np.minimum(fy.astype(int), mh - 2), np.minimum(fx.astype(int), mw - 2)
    ty, tx = (fy - y0)[:, None], (fx - x0)[None, :]
    a = m[np.ix_(y0, x0)] * (1 - tx) + m[np.ix_(y0, x0 + 1)] * tx
    b = m[np.ix_(y0 + 1, x0)] * (1 - tx) + m[np.ix_(y0 + 1, x0 + 1)] * tx
    return a * (1 - ty) + b * ty


def expand_chroma(rgb, factor):
    lum = (rgb @ L2020)[..., None]
    lo = rgb.min(-1, keepdims=True)
    ok = (factor > 1) & (lum > 0) & (lo >= 0) & (lo < lum)
    c = (lum - lo) / np.maximum(lum, 1e-12)
    scale = factor / (1 + (factor - 1) * c)
    return np.where(ok, lum + (rgb - lum) * scale, rgb)


def engine(signal, p=V10, state=None, colour=True, impact=0.0, aware=0.0, area=None):
    """R'G'B' codes (..., 3) in 0...1 -> relative linear BT.2020 (1 = SDR white). state = (adaptation, floor, top)
    or None for the frame's own steady state (only for 2-D images; codes sweeps use the neutral state).
    impact / aware: perceptualImpact and highlightAreaAwareness on the YouTube-decode path (0 in v10); area is the
    bright-area mask (area_mask), computed here for images when needed."""
    s = np.clip(np.asarray(signal, float), 0, 1)
    linear = trim.decode_v2(s)
    t = lut()
    linear = linear * (2.0 ** (p['tone'] * trilinear(t['L'], s)))[..., None]
    lum = np.maximum(linear @ L709, 0)
    if state is None:
        state = proxy_state(lum) if lum.ndim == 2 else (1.0, 0.01, 0.1125)
    if (impact > 0 or aware > 0) and area is None:
        area = area_mask(s, p, impact) if s.ndim == 3 else np.zeros(lum.shape)
    if area is None:
        area = np.zeros(lum.shape)
    skin = skin_weight(s) if impact > 0 else np.zeros(lum.shape)
    expanded_lum = tone_expand(lum, p, *state)
    gain = np.where(lum > 0, expanded_lum / np.maximum(lum, 1e-30), 0.0)
    if aware > 0:
        start = 0.68 - 0.20 * min(max(p['contrast'], 0), 1)
        knee = start + 0.25 * (1 - start)
        curve_exp = lum * gain
        knee_exp = tone_expand(np.array(knee), p, *state)
        reduction = aware * 0.75 * smoothstep(0.30, 0.70, area)
        if impact > 0:
            smax = s.max(-1)
            reduction = reduction * (1 - 0.35 * impact * smoothstep(0.92, 1.0, smax) * (1 - smoothstep(0.55, 0.85, area)))
        reduced = knee_exp + (curve_exp - knee_exp) * (1 - reduction)
        g2 = np.minimum(curve_exp, np.maximum(reduced, lum)) / np.maximum(lum, 1e-30)
        sel = (lum > knee) & (area > 0)
        gain = np.where(sel, g2, gain)
        expanded_lum = np.where(sel, lum * gain, expanded_lum)
    gain = gain * p['level']
    expanded_lum = expanded_lum * p['level']
    if impact > 0 and aware > 0:
        ytr = 0.72 * impact * aware * smoothstep(0.30, 0.70, area)
        held = 1.10 + (expanded_lum - 1.10) * (1 - ytr)
        sel = (area > 0) & (expanded_lum > 1.10)
        gain = np.where(sel, gain * held / np.maximum(expanded_lum, 1e-30), gain)
        expanded_lum = np.where(sel, held, expanded_lum)
    ceiling = output_ceiling(p)
    if impact > 0:
        small = 1 - smoothstep(0.10, 0.42, area)
        core_signal = np.clip(expanded_lum / max(p['level'], 1.0), 0, 1)
        boost = 1 + 0.52 * impact * small * (1 - skin) * smoothstep(0.60, 0.98, core_signal)
        boosted = boost * expanded_lum / np.maximum(1 + (boost - 1) * expanded_lum / ceiling, 1e-6)
        sel = (expanded_lum > 0) & (expanded_lum < ceiling) & (boost > 1)
        gain = np.where(sel, gain * boosted / np.maximum(expanded_lum, 1e-30), gain)
        expanded_lum = np.where(sel, boosted, expanded_lum)
    out = linear * gain[..., None]
    peak_ratio = p['peak'] / p['paper']
    reduction = np.clip(p['satcomp'] * smoothstep(1.0, max(1.001, peak_ratio), expanded_lum / p['level']) * 0.35, 0, 1)
    if impact > 0:
        reduction = reduction * (1 - 0.75 * impact * (1 - skin))
    out = out + (expanded_lum[..., None] - out) * reduction[..., None]
    rgb = out @ M709_2020.T
    if colour:
        rgb = colour_step(rgb, s, p['chroma'])
    if impact > 0:
        factor = 1 + 0.12 * impact * (1 - skin) * smoothstep(1.5, 4.0, expanded_lum)
        rgb = limit_p3(expand_chroma(rgb, factor[..., None]))
    rgb = gamut_compress(rgb, ceiling)
    return np.clip(rgb, 0, ceiling)


def colour_step(rgb, s, strength):
    if not strength > 0:
        return limit_p3(rgb)
    nits = rgb * WHITE
    itp = ictcp(nits)
    off = tetrahedral(lut()['off'], s) * strength
    moved = itp.copy()
    moved[..., 1] += 2 * off[..., 0]
    moved[..., 2] += off[..., 1]
    out = ictcp_inverse(moved)
    before, after = nits @ L2020, out @ L2020
    ok = (after > 1e-9) & (before > 0)
    res = out * (before / np.where(ok, after, 1))[..., None] / WHITE
    return limit_p3(np.where(ok[..., None], res, rgb))


def map_edr_luminance(y, mastering, display):
    """mapEDRLuminance (Presentation.metal)."""
    y = np.maximum(y, 0)
    mastering = max(mastering, 1.0)
    display = min(max(display, 1.0), mastering)
    if display <= 1.0:
        return np.minimum(y, 1.0)
    bounded = np.minimum(y, mastering)
    if display >= mastering - 1e-6:
        return bounded
    x = bounded - 1
    curvature = 1 / (display - 1) - 1 / (mastering - 1)
    mapped = np.minimum(1 + x / np.maximum(1 + curvature * x, 1e-6), display)
    return np.where(y <= 1, y, mapped)


def present(rgb, mastering, display, mapped_lum=None):
    """mapDirectEDR: luminance mapping (default mapEDRLuminance from `mastering` into `display`; or the given
    mapped_lum) applied as a gain, then chroma pulled toward neutral where a channel would pass the display ceiling.
    Returns on-screen relative BT.2020 (1 = SDR white)."""
    lum = np.maximum(rgb @ L2020, 0)
    if mapped_lum is None:
        mapped_lum = map_edr_luminance(lum, mastering, display)
        ceiling = min(max(display, 1.0), max(mastering, 1.0))
    else:
        ceiling = max(display, 1.0)
    mapped = rgb * np.where(lum > 0, mapped_lum / np.maximum(lum, 1e-30), 0)[..., None]
    neutral = mapped_lum[..., None]
    chroma = mapped - neutral
    pos = chroma.max(-1, keepdims=True)
    need = (pos > 0) & (neutral + pos > ceiling)
    scale = np.where(need, np.clip(np.maximum(ceiling - neutral, 0) / np.maximum(pos, 1e-12), 0, 1), 1.0)
    return np.clip(neutral + chroma * scale, 0, ceiling)


def sdr_reference(signal):
    """How a normal SDR player shows the same codes in EDR units: BT.1886 (gamma 2.4) at SDR white 1.0, BT.709
    primaries carried into BT.2020."""
    return (np.clip(signal, 0, 1) ** 2.4) @ M709_2020.T
