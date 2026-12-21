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


# --- Round 4: moving sequences (pans without wrap, zoom, scene cut) and an inter-coded variant -----------------------

SCENE_B = {'plateau': 120.0, 'level': 150.0, 'flip': True, 'seed': 11, 'offset': (37, 211)}


def _content(height, width, frame, pan=0.0, zoom=1.0):
    """Content coordinates (yc, xc) of each pixel in `frame`: the picture moves pan px to the right per frame and is
    scaled by zoom per frame about the frame centre (zoom > 1 zooms in)."""
    yy, xx = np.mgrid[0:height, 0:width].astype(np.float64)
    s = zoom ** frame
    cy, cx = (height - 1) / 2.0, (width - 1) / 2.0
    return cy + (yy - cy) / s, cx + (xx - pan * frame - cx) / s


def _scene_truth(yc, xc, frame, fields, plateau=75.0, level=96.0, flip=False, offset=(0, 0), drift=0.03):
    """The sky and the four detail regions of make_frames, at content coordinates (no wrap: the sky continues)."""
    sx = -1.0 if flip else 1.0
    sky = (level + sx * xc / plateau + yc / (2.8 * plateau)
           + 2.5 * np.sin(xc / 900 + yc / 700) * (75.0 / plateau) + drift * frame)
    t = sky.copy()
    detail, grain = fields
    h, w = detail.shape
    iy = np.floor(yc).astype(np.int64) % h
    ix = np.floor(xc).astype(np.int64) % w
    masks = {}
    for name, (rows, cols) in REGIONS.items():
        m = ((yc >= rows.start + offset[0]) & (yc < rows.stop + offset[0])
             & (xc >= cols.start + offset[1]) & (xc < cols.stop + offset[1]))
        masks[name] = m
    t = np.where(masks['texture'], t + detail[iy, ix], t)
    t = np.where(masks['edge3'], t + 3.0, t)
    t = np.where(masks['edge2'], t + 2.0, t)
    t = np.where(masks['grain'], t + grain[iy, ix], t)
    return t, masks


def _block_sizes(height):
    """(top, size) of each block row: 32 px, 16 px in the lower third, as in make_frames."""
    rows16 = height - height // 3 // 16 * 16
    out, top = [], 0
    while top < height:
        size = 16 if top >= rows16 else 32
        out.append((top, size))
        top += size
    return out


def _inter(t, reference, vectors, height, width, noise, skip_mean=0.35, skip_abs=0.45):
    """Inter coding: each block is predicted from the previous decoded (grain-free) picture displaced by the block's
    integer motion vector; it is kept as predicted (a skipped block, which carries the reference's staircase along
    with the picture) when the prediction is within skip_mean of the truth's mean and skip_abs on average, and coded
    afresh like encode() otherwise. Returns (decoded with grain, decoded without grain)."""
    clean = np.empty_like(t)
    for top, size in _block_sizes(height):
        for left in range(0, width, size):
            sl = (slice(top, top + size), slice(left, left + size))
            block = t[sl]
            dy, dx = vectors(top + size / 2.0, left + size / 2.0)
            ys = np.clip(np.arange(top, min(top + size, height)) - dy, 0, height - 1)
            xs = np.clip(np.arange(left, min(left + size, width)) - dx, 0, width - 1)
            pred = reference[np.ix_(ys, xs)]
            if abs(block.mean() - pred.mean()) < skip_mean and np.abs(block - pred).mean() < skip_abs:
                clean[sl] = pred
            elif block.max() - block.min() < 0.8:
                clean[sl] = np.rint(block.mean())
            else:
                clean[sl] = np.rint(block)
    out = np.rint(clean + noise) if noise is not None else clean.copy()
    return np.clip(out, 0, 255), clean


def _intra(t, height, width, noise):
    """encode() for the block layout of _block_sizes, also returning the grain-free picture."""
    clean = np.rint(t)
    for top, size in _block_sizes(height):
        for left in range(0, width, size):
            block = t[top:top + size, left:left + size]
            if block.max() - block.min() < 0.8:
                clean[top:top + size, left:left + size] = np.rint(block.mean())
    out = np.rint(clean + noise) if noise is not None else clean.copy()
    return np.clip(out, 0, 255), clean


def make_sequence(height=720, width=1280, frames=24, seed=7, plateau=75.0, grain_std=0.0, pan=0.0, zoom=1.0,
                  cut_at=None, codec='intra'):
    """Round 4 sequences: (sources, truths, sky masks, cut frames, detail masks).

    pan: px per frame to the right (the sky continues, nothing wraps; detail regions move out of the frame on
    long fast pans). zoom: scale per frame about the centre. cut_at: frame of a cut to SCENE_B (another slope,
    level, direction and detail position), with the same motion. codec 'intra' codes every frame as make_frames
    does (DC-only where the truth spans < 0.8 code), so the staircase stays on the frame's block grid; 'inter'
    predicts each block from the previous decoded picture moved by the block's motion vector (rounded true motion
    at its centre) and keeps the prediction where it is close enough (skipped blocks), so the staircase moves with
    the picture and is refreshed block by block, as a real encoder does in a pan. The frame after a cut is intra.
    Grain (grain_std) is new every frame and added after decoding, so the same call with grain_std=0 gives the same
    pictures without grain. Sky masks: outside the detail regions with a 33-px margin, as in temporal_study.py;
    detail masks: the texture and edge regions."""
    rng = np.random.default_rng(seed)
    fields_a = (rng.uniform(-2, 2, size=(height, width)), rng.uniform(-0.5, 0.5, size=(height, width)))
    rng_b = np.random.default_rng(SCENE_B['seed'])
    fields_b = (rng_b.uniform(-2, 2, size=(height, width)), rng_b.uniform(-0.5, 0.5, size=(height, width)))
    noise_rng = np.random.default_rng(seed + 1000)
    cy, cx = (height - 1) / 2.0, (width - 1) / 2.0
    sources, truths, skies, details = [], [], [], []
    reference = None
    for f in range(frames):
        yc, xc = _content(height, width, f, pan, zoom)
        if cut_at is not None and f >= cut_at:
            t, masks = _scene_truth(yc, xc, f, fields_b, plateau=SCENE_B['plateau'], level=SCENE_B['level'],
                                    flip=SCENE_B['flip'], offset=SCENE_B['offset'])
        else:
            t, masks = _scene_truth(yc, xc, f, fields_a, plateau=plateau)
        noise = noise_rng.normal(0.0, grain_std, size=(height, width)) if grain_std > 0 else None
        if codec == 'inter' and reference is not None and f != cut_at:
            s = zoom

            def vectors(y, x, f=f, s=s):
                # Displacement of the content at (y, x) since the previous frame, rounded to whole pixels.
                return int(round((y - cy) * (1 - 1 / s))), int(round(pan + (x - pan * f - cx) * (1 - 1 / s)))
            src, reference = _inter(t, reference, vectors, height, width, noise)
        else:
            src, reference = _intra(t, height, width, noise)
        detail = masks['texture'] | masks['edge3'] | masks['edge2'] | masks['grain']
        sky = ~detail
        sky &= metrics_box_mean((~sky).astype(np.float64), 33) == 0
        sources.append(src)
        truths.append(t)
        skies.append(sky)
        details.append(masks['texture'] | masks['edge3'] | masks['edge2'])
    cuts = [cut_at] if cut_at is not None else []
    return sources, truths, skies, cuts, details


def metrics_box_mean(y, size):
    """metrics.box_mean without importing metrics here (synthetic stays dependency-free)."""
    import metrics
    return metrics.box_mean(y, size)
