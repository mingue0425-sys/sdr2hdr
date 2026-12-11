"""Synthetic VP9-like frames for the deblock study.

The truth is a smooth sky: a horizontal slope of one code per 75 px (the median plateau width measured on the
sunset sheet; the "shallow" scene uses 220 px), a gentler vertical slope and a slow curve, drifting 0.03 code per
frame. Coding is modelled per
aligned block: a block whose truth spans less than 0.8 code is coded DC-only (its rounded mean, the source of the
staircase); any other block keeps per-pixel rounding (texture and real edges). Blocks are 32 px, and 16 px in the
lower third, so the frame has both transform sizes. On top of the sky:
- texture: +-2-code static detail (like a face or a crowd);
- edges: a 3-code and a 2-code step, not aligned to the grid;
- grain: +-0.5-code dither, which rounds to 0/1 noise inside flat cells (the case the filter cannot tell from
  quantisation).
"""
import numpy as np

REGIONS = {
    'texture': (slice(60, 260), slice(880, 1180)),
    'edge3': (slice(420, 560), slice(301, 517)),
    'edge2': (slice(420, 560), slice(653, 869)),
    'grain': (slice(80, 240), slice(140, 400)),
}


def truth(height, width, frame, drift=0.03, plateau=75.0):
    """plateau: px per code of the horizontal slope (75 = sunset sky, 220 = a shallow cloudless sky)."""
    yy, xx = np.mgrid[0:height, 0:width].astype(np.float64)
    sky = 96 + xx / plateau + yy / (2.8 * plateau) + 2.5 * np.sin(xx / 900 + yy / 700) * (75.0 / plateau)
    return sky + drift * frame


def encode(t, block_rows_16_from=None, noise=None):
    """DC-only rounding for blocks whose truth spans < 0.8 code, per-pixel rounding elsewhere. noise (grain), when
    given, is added after the codec's choice: a DC-only block decodes to round(round(block mean) + grain), so the
    quantised staircase stays and the grain sits on it as +-1-code dots, a stand-in for grain that survives VP9."""
    h, w = t.shape
    if noise is None:
        noise = np.zeros_like(t)
    out = np.rint(t + noise)
    for top in range(0, h, 8):
        size = 16 if block_rows_16_from is not None and top >= block_rows_16_from else 32
        if top % size:
            continue
        for left in range(0, w, size):
            block = t[top:top + size, left:left + size]
            if block.max() - block.min() < 0.8:
                out[top:top + size, left:left + size] = np.rint(np.rint(block.mean()) + noise[top:top + size, left:left + size])
    return np.clip(out, 0, 255)


def make_frames(height=720, width=1280, frames=12, seed=7, plateau=75.0, grain_std=0.0, pan=0):
    """(source codes, truth) per frame. Detail patterns are fixed over time, like real static texture. grain_std > 0
    adds Gaussian film grain over the whole frame, new every frame, after the codec's DC-only choice; the truth
    returned is then the grain-free picture (what the staircase should become). pan > 0 moves the whole picture
    pan px to the right per frame (wrapping), before coding, so detail and edges move; region masks then move
    with it (see region_at)."""
    rng = np.random.default_rng(seed)
    detail = rng.uniform(-2, 2, size=(height, width))
    grain = rng.uniform(-0.5, 0.5, size=(height, width))
    sources, truths = [], []
    for f in range(frames):
        t = truth(height, width, f, plateau=plateau)
        r = REGIONS['texture']
        t[r] += detail[r]
        r = REGIONS['edge3']
        t[r] += 3.0
        r = REGIONS['edge2']
        t[r] += 2.0
        r = REGIONS['grain']
        t[r] += grain[r]
        if pan:
            t = np.roll(t, pan * f, axis=1)
        noise = rng.normal(0.0, grain_std, size=(height, width)) if grain_std > 0 else None
        sources.append(encode(t, block_rows_16_from=height - height // 3 // 16 * 16, noise=noise))
        truths.append(t)
    return sources, truths


def staircase(height=256, width=512, codes_over_height=4.0, block=32):
    """Plan Task 3 fixture: g(y) = 100 + codes*y/height, each aligned block set to round(mean of g)."""
    g = 100 + codes_over_height * np.arange(height) / height
    y = np.zeros((height, width))
    for top in range(0, height, block):
        y[top:top + block, :] = np.rint(g[top:top + block].mean())
    return y, np.broadcast_to(g[:, None], (height, width)).copy()


def region_at(shape, names, frame=0, pan=0):
    """Mask of the named REGIONS as they sit in frame `frame` of a make_frames(pan=...) sequence."""
    m = np.zeros(shape, dtype=bool)
    for name in names:
        m[REGIONS[name]] = True
    return np.roll(m, pan * frame, axis=1) if pan else m
