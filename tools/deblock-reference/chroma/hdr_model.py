"""A numpy model of the engine's per-pixel SDR -> HDR path, enough to measure chroma steps after expansion.

Mirrors transformSignalRGB in Sources/HDRCore/Shaders/SDRToHDR.metal for the parts that touch a smooth sky:
BT.709 Y'CbCr (limited range, 8-bit codes) -> R'G'B' -> linear (BT.1886, gamma 2.4) -> V4 toneExpand (revision 2,
first-frame shadow band) on BT.709 luminance -> gain on linear RGB -> highlight saturation compensation -> BT.709 to
BT.2020 -> chroma expansion (film decode 1.25, or perceptual impact) -> gamut compress -> PQ at paper white.
Left out: the impact core boost and toe, area awareness, skin weighting (skin weight taken as 0), YouTube decodes
and trim, scene statistics. perceptualImpact is 0 in every preset on this branch; 'v5-impact' (impact 1) is a
rough what-if: its emissive driver (gain from the largest channel) is modelled, its core boost is not. Then ICtCp (BT.2100) and Delta E ITP (BT.2124: 720 * sqrt(dI^2 + (0.5 dCt)^2 + dCp^2), 1 = JND).
"""
import numpy as np

KR, KB = 0.2126, 0.0722
BT709_LUMA = np.array([0.2126, 0.7152, 0.0722])
BT2020_LUMA = np.array([0.2627, 0.6780, 0.0593])
M709_TO_2020 = np.array([[0.6274040, 0.3292820, 0.0433136],
                         [0.0690970, 0.9195400, 0.0113612],
                         [0.0163916, 0.0880132, 0.8955950]])
LMS_FROM_2020 = np.array([[1688, 2146, 262], [683, 2951, 462], [99, 309, 3688]]) / 4096.0
# Metal float3x3(c0, c1, c2) takes columns; these are the same matrices as rows.
M2020_TO_P3 = np.array([[1.34357825, -0.282179671, -0.0613985821],
                        [-0.0652974528, 1.07578792, -0.0104904631],
                        [0.00282178726, -0.0195984945, 1.01677671]])
MP3_TO_2020 = np.array([[0.753833034, 0.198597369, 0.0475695966],
                        [0.045743849, 0.94177722, 0.0124789312],
                        [-0.00121034035, 0.0176017173, 0.983608623]])
P3_LUMA = np.array([0.228974495, 0.691740266, 0.0792852397])
ICTCP_FROM_LMS = np.array([[2048, 2048, 0], [6610, -13613, 7003], [17933, -17390, -543]]) / 4096.0

# calibratedV5 (HDRConfiguration.swift) unless noted.
PRESETS = {
    'v5': dict(paper=203.30556, peak=1408.8245, highlight=0.86, contrast=0.8019736, satcomp=0.4161492,
               shadow=0.7381159, chroma=1.0, impact=0.0),
    'v5-film': dict(paper=203.30556, peak=1408.8245, highlight=0.86, contrast=0.8019736, satcomp=0.4161492,
                    shadow=0.7381159, chroma=1.25, impact=0.0),
    'v5-impact': dict(paper=203.30556, peak=1408.8245, highlight=0.86, contrast=0.8019736, satcomp=0.4161492,
                      shadow=0.7381159, chroma=1.0, impact=1.0),
}


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / max(e1 - e0, 1e-6), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def ycbcr_to_rgb(y, cb, cr):
    """8-bit limited-range codes (float, may be fractional) -> R'G'B' in 0...1 (BT.709 matrix)."""
    yn = (y - 16.0) / 219.0
    cbn = (cb - 128.0) / 224.0
    crn = (cr - 128.0) / 224.0
    r = yn + 1.5748 * crn
    g = yn - 0.187324 * cbn - 0.468124 * crn
    b = yn + 1.8556 * cbn
    return np.stack([r, g, b], axis=-1)


def rgb_to_ycbcr(rgb):
    """R'G'B' 0...1 -> float limited-range codes (inverse of ycbcr_to_rgb)."""
    r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    yn = KR * r + (1 - KR - KB) * g + KB * b
    cbn = (b - yn) / 1.8556
    crn = (r - yn) / 1.5748
    return 16 + 219 * yn, 128 + 224 * cbn, 128 + 224 * crn


def tone_expand(lum, p):
    """V4 (toneCurveRevision 2) with no scene statistics: shadowFloor 0.01, shadowTop 0.1125."""
    y = np.clip(lum, 0.0, 1.0)
    peak_ratio = p['peak'] / p['paper']
    shoulder_start = 0.68 - 0.20 * np.clip(p['contrast'], 0, 1)
    t = smoothstep(shoulder_start, 1.0, y)
    shoulder = t * t * (3 - 2 * t)
    strength = np.clip(p['highlight'], 0, 1)
    floor, top = 0.01, 0.1125
    shadow_w = 1 - smoothstep(floor, top, y)
    lowmid = (peak_ratio - 1) * strength * 0.08 * smoothstep(floor, top, y) * y
    sh = (peak_ratio - 1) * strength * shoulder * y
    prot = 1 - 0.90 * np.clip(p['shadow'], 0, 1) * shadow_w
    return np.clip(y + (lowmid + sh) * prot, y, peak_ratio)


def expand_chroma(rgb, factor):
    lum = rgb @ BT2020_LUMA
    mn = rgb.min(axis=-1)
    ok = (factor > 1.0) & (lum > 0) & (mn >= 0) & (mn < lum)
    c = np.where(ok, (lum - mn) / np.maximum(lum, 1e-12), 0.0)
    scale = np.where(ok, factor / (1 + (factor - 1) * c), 1.0)
    return lum[..., None] + (rgb - lum[..., None]) * scale[..., None]


def limit_to_display_p3(bt):
    """HDRColorMath.limitToDisplayP3: toward neutral at constant luminance until no P3 channel is negative."""
    p3 = bt @ M2020_TO_P3.T
    low = p3.min(axis=-1)
    y = p3 @ P3_LUMA
    scale = np.where(y > 0, np.clip(y / np.maximum(y - low, 1e-12), 0, 1), 1.0)
    fixed = np.maximum(y[..., None] + (p3 - y[..., None]) * scale[..., None], 0) @ MP3_TO_2020.T
    return np.where((low < 0)[..., None], fixed, bt)


def gamut_compress(rgb, peak_ratio):
    lum = np.maximum(rgb @ BT2020_LUMA, 0.0)
    mn, mx = rgb.min(axis=-1), rgb.max(axis=-1)
    s = np.ones_like(lum)
    s = np.where((mn < 0) & (lum > 0), np.minimum(s, lum / np.maximum(lum - mn, 1e-6)), s)
    s = np.where((mx > peak_ratio) & (mx > lum),
                 np.minimum(s, np.maximum(peak_ratio - lum, 0) / np.maximum(mx - lum, 1e-6)), s)
    s = np.clip(s, 0, 1)
    return lum[..., None] + (rgb - lum[..., None]) * s[..., None]


def pq_encode(nits):
    m1, m2 = 2610 / 16384, 2523 / 32
    c1, c2, c3 = 3424 / 4096, 2413 / 128, 2392 / 128
    l = np.clip(nits / 10000.0, 0, 1)
    pw = l ** m1
    return ((c1 + c2 * pw) / (1 + c3 * pw)) ** m2


def to_bt2020_nits(y, cb, cr, preset='v5', expand=True):
    """Stored 8-bit codes (luma resolution, chroma already upsampled) -> linear BT.2020 nits.
    expand=False gives the plain SDR display (BT.1886 at paper white) for comparison."""
    p = PRESETS[preset]
    peak_ratio = p['peak'] / p['paper']
    sig = np.clip(ycbcr_to_rgb(y, cb, cr), 0, 1)
    lin = sig ** 2.4
    if not expand:
        return (lin @ M709_TO_2020.T) * p['paper']
    lum = np.maximum(lin @ BT709_LUMA, 0)
    impact = p['impact']
    driver = lum
    if impact > 0:
        maxlin = np.clip(lin.max(axis=-1), 0, 1)
        mix = min(1.0, impact * 1.35) * smoothstep(0.30, 0.80, maxlin)
        driver = lum + (maxlin - lum) * mix
    gain = np.where(driver > 0, tone_expand(driver, p) / np.maximum(driver, 1e-12), 0.0)
    explum = lum * gain
    expanded = lin * gain[..., None]
    red = np.clip(p['satcomp'] * smoothstep(1.0, max(1.001, peak_ratio), explum) * 0.35, 0, 1)
    if impact > 0:
        red = red * (1 - 0.75 * impact)
    expanded = expanded + (explum[..., None] - expanded) * red[..., None]
    bt = expanded @ M709_TO_2020.T
    if impact > 0:
        maxlin = np.clip(lin.max(axis=-1), 0, 1)
        factor = max(p['chroma'], 1 + 0.22 * impact) + 0.30 * impact * smoothstep(0.45, 0.95, maxlin)
        bt = limit_to_display_p3(expand_chroma(bt, factor))
    elif p['chroma'] > 1:
        bt = expand_chroma(bt, np.full(bt.shape[:-1], p['chroma']))
    bt = gamut_compress(bt, peak_ratio)
    return np.clip(bt, 0, peak_ratio) * p['paper']


def ictcp(nits):
    lms = nits @ LMS_FROM_2020.T
    return pq_encode(np.maximum(lms, 0)) @ ICTCP_FROM_LMS.T


def delta_itp(a, b, chroma_only=False):
    """Delta E ITP between ICtCp arrays a and b (last axis I, Ct, Cp). chroma_only drops the I term."""
    d = a - b
    di = 0.0 if chroma_only else d[..., 0]
    return 720.0 * np.sqrt(di * di + (0.5 * d[..., 1]) ** 2 + d[..., 2] ** 2)
