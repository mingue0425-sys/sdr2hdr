"""Synthetic 4:2:0 8-bit frames for the chroma staircase study.

Each scene is a smooth colour field defined in continuous luma-pixel coordinates (x, y of pixel centres, so pixel
(i, j) is at x = i + 0.5, y = j + 0.5), given as R'G'B' keyframes along y plus a slow horizontal term. From it:
- truth Y'CbCr at every luma pixel (float codes): what the HDR output should be;
- stored luma: VP9-like coding as in ../synthetic.py (DC-only where an aligned 32/16-px block spans < luma_dc codes,
  per-pixel rounding elsewhere), or 'exact' (float, to isolate chroma);
- stored chroma at 4:2:0 with 'left' siting (chroma sample (i, j) at luma x = 2i + 0.5, y = 2j + 1.0, the H.264/HEVC
  default), coded the same way on chroma blocks of 16 px (8 px in the lower third, i.e. 32/16 luma px):
  DC-only where the block's truth spans < chroma_dc codes. Real encoders quantise chroma harder (chroma QP offsets,
  4:2:0 rate), so chroma_dc 2.0 ('harsh') is studied next to 0.8.
Optional detail for the bleed and edge tests (detail=True), all fixed to the content so they move with a pan:
- 'disc': a saturated red disc with a sharp edge; 'line': a 2-px cyan line (thinner than a chroma sample pair);
- 'building': a dark block (luma -70 codes) whose chroma differs from the sky by 0.7 code: a real luma edge where
  the chroma gate alone would let the filter run, so only the luma guard keeps the sky's chroma out of it;
- 'tint': a patch with Cb +2 / Cr -2 codes and no luma change, a faint colour edge that must stay (like the luma
  study's 2-code edge);
- 'texture': static detail, luma +-2 codes with its own chroma detail of +-0.6 code (fabric, foliage, skin pores):
  chroma texture under a 1-code range that a chroma-only gate would take for staircase.
Optional chroma grain (chroma_grain: std in codes, new every frame, after the coding choice, as ../synthetic.py).
"""
import numpy as np
from hdr_model import rgb_to_ycbcr

# R'G'B' keyframes from top (t = 0) to bottom (t = 1).
SCENES = {
    # Deep blue-violet at the top to orange and yellow at the horizon.
    'sunset': [(0.0, (0.22, 0.24, 0.48)), (0.45, (0.72, 0.45, 0.50)), (0.75, (0.98, 0.62, 0.34)),
               (1.0, (1.0, 0.80, 0.42))],
    # Clear blue sky, saturated at the top, paler at the horizon.
    'bluesky': [(0.0, (0.20, 0.42, 0.82)), (1.0, (0.62, 0.78, 0.94))],
    # Bright warm glow around the sun: near white, where the expansion gain is largest.
    'glow': [(0.0, (0.96, 0.70, 0.45)), (1.0, (1.0, 0.93, 0.80))],
    # Dusk: dark purple to dark red, low luminance.
    'dusk': [(0.0, (0.10, 0.08, 0.20)), (1.0, (0.30, 0.12, 0.14))],
}
H_SWING = 0.03  # R'G'B' change across the width (a gentle diagonal, so contours are not purely horizontal)


def field(scene, x, y, height, width, drift=0.0):
    """R'G'B' (..., 3) of the scene at luma coordinates x, y (arrays)."""
    keys = SCENES[scene]
    t = np.clip(y / height + 0.015 * np.sin(x / width * 3.1), 0, 1)
    ts = np.array([k[0] for k in keys])
    cs = np.array([k[1] for k in keys])
    rgb = np.stack([np.interp(t, ts, cs[:, c]) for c in range(3)], axis=-1)
    tilt = H_SWING * (x / width - 0.5)
    rgb = rgb + np.stack([tilt, 0.5 * tilt, -tilt], axis=-1) + drift
    return np.clip(rgb, 0.0, 1.0)


def add_detail(rgb, x, y, height, width):
    """A saturated red disc (sharp edge) and a thin cyan line, for the bleed and edge-colour tests."""
    out = rgb.copy()
    cx, cy, r = 0.30 * width, 0.55 * height, 0.08 * height
    disc = (x - cx) ** 2 + (y - cy) ** 2 <= r * r
    out[disc] = (0.85, 0.12, 0.10)
    line = (np.abs(x - 0.72 * width) <= 1.0) & (y > 0.2 * height) & (y < 0.8 * height)
    out[line] = (0.10, 0.80, 0.85)
    return out, disc, line


def detail_masks(x, y, height, width):
    """Masks of the YCbCr-domain details at content coordinates x, y."""
    building = (x > 0.80 * width) & (x < 0.93 * width) & (y > 0.62 * height)
    tint = (x > 0.45 * width) & (x < 0.60 * width) & (y > 0.30 * height) & (y < 0.45 * height)
    return building, tint


def texture_mask(x, y, height, width):
    return (x > 0.05 * width) & (x < 0.22 * width) & (y > 0.10 * height) & (y < 0.35 * height)


_TEXTURE = {}


def _texture_fields(height, width):
    key = (height, width)
    if key not in _TEXTURE:
        rng = np.random.default_rng(23)
        _TEXTURE[key] = rng.uniform(-1, 1, size=(3, height, width))
    return _TEXTURE[key]


def ycc_detail(ycc, x, y, height, width):
    yv, cb, cr = ycc
    tex = texture_mask(x, y, height, width)
    fields = _texture_fields(height, width)
    ix = np.floor(x).astype(np.int64) % width
    iy = np.floor(y).astype(np.int64) % height
    yv = np.where(tex, yv + 2.0 * fields[0][iy, ix], yv)
    cb = np.where(tex, cb + 0.6 * fields[1][iy, ix], cb)
    cr = np.where(tex, cr + 0.6 * fields[2][iy, ix], cr)
    building, tint = detail_masks(x, y, height, width)
    yv = np.where(building, yv - 70.0, yv)
    cb = np.where(building, cb + 0.7, cb)
    cr = np.where(building, cr + 0.7, cr)
    cb = np.where(tint, cb + 2.0, cb)
    cr = np.where(tint, cr - 2.0, cr)
    return yv, cb, cr


def _code(plane, block, dc, lower_from=None):
    """VP9-like coding of a float plane: DC-only (rounded mean) for blocks spanning < dc, else per-pixel rounding.
    block: block size; blocks starting at row >= lower_from use block // 2."""
    h, w = plane.shape
    out = np.rint(plane)
    top = 0
    while top < h:
        size = block // 2 if lower_from is not None and top >= lower_from else block
        for left in range(0, w, size):
            b = plane[top:top + size, left:left + size]
            if b.max() - b.min() < dc:
                out[top:top + size, left:left + size] = np.rint(b.mean())
        top += size
    return np.clip(out, 0, 255)


def make_frame(scene, height=720, width=1280, luma_dc=0.8, chroma_dc=0.8, luma='coded', detail=False, drift=0.0,
               shift=0.0, chroma_grain=0.0, rng=None):
    """Returns dict: truth Y/Cb/Cr at luma res (float), stored Y (luma res), stored Cb/Cr (chroma res), and the
    detail masks at luma res (content coordinates). shift moves the picture right by that many luma px (a pan)."""
    yy, xx = np.mgrid[0:height, 0:width].astype(np.float64) + 0.5
    xs = xx - shift
    rgb = field(scene, xs, yy, height, width, drift)
    disc = line = building = tint = np.zeros((height, width), bool)
    if detail:
        rgb, disc, line = add_detail(rgb, xs, yy, height, width)
        building, tint = detail_masks(xs, yy, height, width)
        texture = texture_mask(xs, yy, height, width)
    else:
        texture = building
    ty, tcb, tcr = rgb_to_ycbcr(rgb)
    if detail:
        ty, tcb, tcr = ycc_detail((ty, tcb, tcr), xs, yy, height, width)
    hc, wc = height // 2, width // 2
    cy, cx = np.mgrid[0:hc, 0:wc].astype(np.float64)
    cxl, cyl = 2 * cx + 0.5 - shift, 2 * cy + 1.0  # left siting, in luma coordinates of pixel centres
    crgb = field(scene, cxl, cyl, height, width, drift)
    if detail:
        crgb, _, _ = add_detail(crgb, cxl, cyl, height, width)
    cyv, ccb, ccr = rgb_to_ycbcr(crgb)
    if detail:
        _, ccb, ccr = ycc_detail((cyv, ccb, ccr), cxl, cyl, height, width)
    lower = height - height // 3 // 16 * 16
    sy = ty.copy() if luma == 'exact' else _code(ty, 32, luma_dc, lower)
    scb = ccb.copy() if chroma_dc is None else _code(ccb, 16, chroma_dc, lower // 2)
    scr = ccr.copy() if chroma_dc is None else _code(ccr, 16, chroma_dc, lower // 2)
    if chroma_grain > 0:
        rng = rng if rng is not None else np.random.default_rng(5)
        scb = np.clip(np.rint(scb + rng.normal(0, chroma_grain, scb.shape)), 0, 255)
        scr = np.clip(np.rint(scr + rng.normal(0, chroma_grain, scr.shape)), 0, 255)
    return dict(truth=(ty, tcb, tcr), y=sy, cb=scb, cr=scr, disc=disc, line=line, building=building, tint=tint,
                texture=texture, lower=lower)


def upsample(c, height, width, mode='nearest'):
    """Chroma plane (h/2, w/2) -> luma res. 'nearest' = the engine's legacy integer lookup (x/2, y/2);
    'bilinear' = siting-aware bilinear for left siting (sample i at luma x = 2i + 0.5, y = 2j + 1.0)."""
    if mode == 'nearest':
        return np.repeat(np.repeat(c, 2, axis=0), 2, axis=1)[:height, :width]
    hc, wc = c.shape
    x = np.arange(width) + 0.5
    y = np.arange(height) + 0.5
    fx = np.clip((x - 0.5) / 2.0, 0, wc - 1)
    fy = np.clip((y - 1.0) / 2.0, 0, hc - 1)
    x0 = np.floor(fx).astype(int); x1 = np.minimum(x0 + 1, wc - 1); ax = fx - x0
    y0 = np.floor(fy).astype(int); y1 = np.minimum(y0 + 1, hc - 1); ay = fy - y0
    top = c[y0][:, x0] * (1 - ax) + c[y0][:, x1] * ax
    bot = c[y1][:, x0] * (1 - ax) + c[y1][:, x1] * ax
    return top * (1 - ay)[:, None] + bot * ay[:, None]
