"""Look candidates on top of calibrated-v10-youtube, and the frames they are measured on.

Engine side (SDRToHDR.metal features that already exist, off in v10):
- 'v10'        the preset as it is.
- 'punch'      perceptualImpact 1 on the YouTube-decode path: small bright cores boosted up to +52% (coreBoost),
               highlight saturation compensation mostly lifted, highlight colour expanded up to x1.12.
- 'punch-hold' punch plus highlightAreaAwareness 1: broad bright areas held toward 1.10x SDR white (ytReduction),
               so a small light stands out against a broad bright surface.

Presentation side (Presentation.metal, mapDirectEDR; all equal to v10 when the display headroom H is at least the
preset's presentation peak P = 5.38):
- 'as-is'      the player today: luminance above 1 squeezed from P into H with the hyperbolic shoulder.
- 'fit'        headroom fit: scale the whole picture by k = (H / P)^0.75 first, then the same shoulder from k P into H.
               Midtones come down, the brightest part keeps more of its contrast.
- 'fit-full'   k = H / P: plain scale, no squeeze at all (darkest; the upper bound on highlight contrast).
- 'fit-detail' 'fit' with the shoulder evaluated on a guided-filter base of log luminance and the local detail
               (pixel / base) put back, so texture in clouds and snow is not flattened by the squeeze.
"""
import os
import subprocess

import numpy as np

import v10_model as m

ENGINES = {'v10': dict(impact=0.0, aware=0.0), 'punch': dict(impact=1.0, aware=0.0),
           'punch-hold': dict(impact=1.0, aware=1.0)}
PRESENTATIONS = ('as-is', 'fit', 'fit-full', 'fit-detail')
FIT_EXPONENT = 0.75
DETAIL_RADIUS = 0.02        # guided filter radius, share of the frame height
DETAIL_EPS = 0.04           # guided filter regularisation, (log2 units)^2
DETAIL_STRENGTH = 1.0       # 1 keeps the local log contrast of the unsqueezed picture


def fit_scale(display, peak, exponent=FIT_EXPONENT):
    if not np.isfinite(display) or display >= peak:
        return 1.0
    return float((max(display, 1.0) / peak) ** exponent)


def box(a, r):
    """Mean over a (2r+1)^2 window, edges clamped by normalising with the window count."""
    pad = np.pad(a, r, mode='edge')
    c = np.cumsum(np.cumsum(pad, 0), 1)
    c = np.pad(c, ((1, 0), (1, 0)))
    h, w = a.shape
    n = 2 * r + 1
    s = c[n:n + h, n:n + w] - c[0:h, n:n + w] - c[n:n + h, 0:w] + c[0:h, 0:w]
    return s / (n * n)


def guided(i, r, eps):
    """He et al. guided filter of i guided by itself."""
    mi = box(i, r)
    var = box(i * i, r) - mi * mi
    a = var / (var + eps)
    b = mi - a * mi
    return box(a, r) * i + box(b, r)


def present(rgb, kind, display, peak=None):
    """On-screen relative BT.2020 for engine output rgb under presentation `kind` at headroom `display`."""
    peak = m.presentation_peak() if peak is None else peak
    if kind == 'as-is':
        return m.present(rgb, peak, display)
    if kind == 'fit-full':
        k = min(1.0, max(display, 1.0) / peak) if np.isfinite(display) else 1.0
        return m.present(rgb * k, peak * k, display)
    k = fit_scale(display, peak)
    if kind == 'fit':
        return m.present(rgb * k, peak * k, display)
    if kind == 'fit-detail':
        scaled = rgb * k
        if k >= 1.0:
            return m.present(scaled, peak, display)
        lum = np.maximum(scaled @ m.L2020, 1e-6)
        log = np.log2(lum)
        r = max(1, int(round(DETAIL_RADIUS * lum.shape[0])))
        base = guided(log, r, DETAIL_EPS)
        detail = log - base
        base_lum = 2.0 ** base
        mapped_base = m.map_edr_luminance(base_lum, peak * k, display)
        # below 1 the shoulder is the identity, so the result equals the plain mapping there
        mapped = mapped_base * 2.0 ** (DETAIL_STRENGTH * detail)
        plain = m.map_edr_luminance(lum, peak * k, display)
        w = m.smoothstep(0.7, 1.0, base_lum)
        mapped = plain + (mapped - plain) * w
        mapped = np.minimum(mapped, display)
        return m.present(scaled, peak * k, display, mapped_lum=mapped)
    raise ValueError(kind)


def render(signal, engine='v10', presentation='as-is', display=2.0, state=None):
    out = m.engine(signal, state=state, **ENGINES[engine])
    return out, present(out, presentation, display)


# --- frames ---------------------------------------------------------------------------------------------------------

def decode(path, vf, count, width, height, start=None):
    """R'G'B' codes 0...1 (BT.709 limited range to full) from ffmpeg, as float32 (count, h, w, 3)."""
    cmd = ['ffmpeg', '-v', 'error']
    if start is not None:
        cmd += ['-ss', f'{start:.3f}']
    cmd += ['-i', path, '-vf', vf + ',format=rgb48le', '-frames:v', str(count), '-f', 'rawvideo', '-']
    raw = subprocess.run(cmd, check=True, capture_output=True).stdout
    a = np.frombuffer(raw, '<u2').reshape(-1, height, width, 3)
    return a.astype(np.float32) / 65535.0


def scale_filter(width, height, crop=None):
    c = f'crop={crop[2]}:{crop[3]}:{crop[0]}:{crop[1]},' if crop else ''
    return (c + f'scale={width}:{height}:flags=area:in_range=tv:out_range=pc:in_color_matrix=bt709:'
            'out_color_matrix=bt709')


def caminandes(root):
    return os.path.join(root, 'data_video', 'virgin_candidates', 'dvb_live_linear_caminandes_hevc_uhd_sdr_hlg',
                        'DVB_LiveLinear_03_HEVC_UHD_SDR.mp4')


def test_card(width=960, height=540):
    """Synthetic SDR codes: grey ramp, colour and skin patches, a broad white wall with small lights, a soft sky."""
    img = np.zeros((height, width, 3), np.float32)
    rows = height // 4
    ramp = np.linspace(0, 1, width, dtype=np.float32)
    img[:rows] = ramp[None, :, None]
    # patches (sRGB-ish code values): dark skin, light skin, blue sky, foliage, red, green, blue, yellow, orange, cyan
    patches = [(0.45, 0.32, 0.27), (0.77, 0.59, 0.51), (0.38, 0.48, 0.61), (0.34, 0.42, 0.26), (0.69, 0.20, 0.22),
               (0.27, 0.58, 0.29), (0.21, 0.24, 0.59), (0.93, 0.78, 0.13), (0.87, 0.48, 0.17), (0.20, 0.53, 0.65),
               (0.96, 0.86, 0.80), (0.98, 0.70, 0.60)]
    pw = width // len(patches)
    for i, c in enumerate(patches):
        img[rows:2 * rows, i * pw:(i + 1) * pw] = c
    # broad white wall (left) and small lights on a mid scene (right)
    band = slice(2 * rows, 3 * rows)
    img[band] = 0.42
    img[band, : width // 3] = 0.97
    yy, xx = np.mgrid[2 * rows:3 * rows, 0:width]
    for k, (cx, rad) in enumerate([(0.45, 3), (0.55, 6), (0.65, 10), (0.78, 16), (0.90, 24)]):
        d = np.hypot(xx - cx * width, yy - 2.5 * rows)
        img[band][d < rad] = 1.0
    # soft sky gradient (banding) with a dark ridge (halo test)
    sky = np.linspace(0.62, 0.92, rows, dtype=np.float32)[:, None, None] * np.array([0.82, 0.92, 1.0], np.float32)
    img[3 * rows:] = sky[:height - 3 * rows]
    ridge = (yy[:height - 3 * rows] - 2 * rows) > (height - 3 * rows) * (0.6 + 0.2 * np.sin(xx[:height - 3 * rows] / 60))
    img[3 * rows:][ridge] = (0.18, 0.16, 0.14)
    return img
