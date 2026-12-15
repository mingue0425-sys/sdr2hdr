"""Presentation-pass candidates from the inverse-tone-mapping survey (docs/ITM_RESEARCH.md), on v10's engine output.

Every candidate keeps v10's engine (SDRToHDR.metal, calibrated-v10-youtube) and changes only the presentation step
(Presentation.metal, mapDirectEDR), so v10's midtones stay where the blind viewings put them.

- 'v10'       today: luminance above 1 squeezed from P (= 5.38) into the screen's headroom H, then any channel that
              would pass H pulled toward neutral (desaturation, with a hue shift in perceptual terms).
- 'huesafe'   colour-preserving top (after SMPTE ST 2094-40 / HDR10+ style maxRGB handling, applied only where it is
              needed): when the luminance-mapped pixel still has a channel above H, first scale the whole pixel down
              by (H / maxRGB)^ALPHA (keeps its chromaticity exactly, costs some luminance), then let today's
              desaturation take care of what is left. ALPHA 0 = v10, 1 = pure scale. Pixels whose channels all stay
              within H (every neutral and every midtone pixel) are bit-for-bit v10.
- 'deep'      shadow depth: v10 at H = 2 lifts the shadows more than the midtones (+1.7 to +1.9 stop at codes
              0.02-0.1 against +1.2 stop at mid grey, relative to a BT.1886 SDR picture). Below an anchor at v10's
              mid grey (0.45) the log-luminance slope is raised from 1 to G with a C1 knee of width W stops, so
              mid grey and everything brighter stay exactly v10 and the deep shadows come down by at most
              DEEP_CAP stops.
- 'huesafe+deep'  both.

All are per-pixel functions of the engine output (no neighbourhood reads), so they cannot form block-shaped
patches and add no frame-to-frame variation of their own; on the GPU they are a few ALU operations in the
existing fragment shader.
"""
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'hdr-look'))
import v10_model as m  # noqa: E402

ALPHA = 0.5          # huesafe: share (in log terms) of the overflow taken by scaling instead of desaturating
DEEP_G = 1.06        # deep: log slope below the anchor (1 = v10; 1.10 restores BT.1886 shadow contrast)
DEEP_ANCHOR = 0.45   # deep: v10's on-screen mid grey (code 0.5), relative to SDR white
DEEP_W = 1.5         # deep: knee width in stops
DEEP_CAP = 0.6       # deep: largest darkening, stops
CANDIDATES = ('v10', 'huesafe', 'huesafe1', 'deep', 'deep10', 'huesafe+deep')


def deep_gain(lum, g=DEEP_G, anchor=DEEP_ANCHOR, w=DEEP_W, cap=DEEP_CAP):
    """Luminance multiplier (<= 1) of the shadow-depth curve; exactly 1 at and above the anchor."""
    ell = np.log2(np.maximum(lum, 1e-7) / anchor)
    neg = np.minimum(ell, 0.0)
    # f(L) = L + (g - 1) (L + w (1 - e^(L / w))) for L < 0: f(0) = 0, f'(0) = 1, slope g far below
    delta = (g - 1.0) * (neg + w * (1.0 - np.exp(neg / w)))
    return 2.0 ** np.maximum(delta, -cap)


def present(rgb, kind, display, peak=None, alpha=ALPHA, g=DEEP_G):
    """On-screen relative BT.2020 (1 = SDR white) of engine output rgb under candidate kind at headroom display."""
    peak = m.presentation_peak() if peak is None else peak
    if kind == 'v10':
        return m.present(rgb, peak, display)
    if kind == 'huesafe1':
        kind, alpha = 'huesafe', 1.0
    if kind == 'deep10':
        kind, g = 'deep', 1.10
    lum = np.maximum(rgb @ m.L2020, 0)
    if 'deep' in kind:
        k = deep_gain(lum, g=g)
        rgb = rgb * k[..., None]
        lum = lum * k
    mapped_lum = m.map_edr_luminance(lum, peak, display)
    if 'huesafe' not in kind:
        return m.present(rgb, peak, display, mapped_lum=mapped_lum)
    ceiling = min(max(display, 1.0), max(peak, 1.0))
    ratio = np.where(lum > 0, mapped_lum / np.maximum(lum, 1e-30), 0.0)
    mapped = rgb * ratio[..., None]
    top = mapped.max(-1)
    s = np.where(top > ceiling, (ceiling / np.maximum(top, 1e-30)) ** alpha, 1.0)
    # m.present redoes the luminance gain from rgb and mapped_lum, so hand it the scaled pair
    return m.present(rgb * s[..., None], peak, display, mapped_lum=mapped_lum * s)


def overflow_mask(rgb, display, peak=None):
    """Pixels where v10's presentation desaturates (a channel would pass the ceiling after the luminance squeeze)."""
    peak = m.presentation_peak() if peak is None else peak
    lum = np.maximum(rgb @ m.L2020, 0)
    mapped_lum = m.map_edr_luminance(lum, peak, display)
    mapped = rgb * np.where(lum > 0, mapped_lum / np.maximum(lum, 1e-30), 0.0)[..., None]
    ceiling = min(max(display, 1.0), max(peak, 1.0))
    return mapped.max(-1) > ceiling * (1 + 1e-6)
