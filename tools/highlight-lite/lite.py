"""Lighter variants of the highlight-recovery map passes (numpy, float32).

Starts from the CPU port of the Metal draft (metal_port_ref.py, a copy of
highlight-recovery-metal aa4a996 tools/highlight-recovery/metal_port.py) and
swaps single stages, so every variant can be compared with the draft on the
same frames. The per-pixel step in the main kernel (`apply`) is the draft's,
unchanged; only how the map is built differs.

Options (LiteOptions), all off = the draft exactly:

  dist        'jfa'      draft: jump flooding from step 2^ceil(log2(max side))
              'jfa_cap'  jump flooding from the first power of two >= cap
              'sep'      two separable passes (rows, then columns), exact
                         Euclidean distance inside a window of +-cap cells;
                         the outside distance (rim ring and glow, <= 4.5
                         cells) in the same two passes with a +-5 window
  cap_frac    inside-distance cap as a share of map height (default 0.13,
              just above the size guard 0.12, past which the dome is 0)
  levels      'all' or an int: top pyramid level of the max and slope
              pyramids ('auto' = first level whose cell is >= 2 * cap)
  colour_levels  the same for the colour pyramid
  colour_level  pyramid level the colour fill is pulled down to (0 draft,
              1 = colour map at half the map resolution, read bilinearly)
  f16         store every intermediate texture as float16 (rounded)
  region      None or (tile, reach_frac): only tiles of tile x tile cells
              within reach_frac * map height of a tile with a clipped cell are
              computed; the rest of the map is 0 and gives no weight
  map_scale   source pixels per map cell (draft: 4 at 4K)

Fusions that do not change arithmetic (colour and slope pyramids in one
dispatch, several pyramid levels per dispatch, prepare inside coverage,
ring/glow inside the column distance pass, the last pull inside the final
map pass) are cost-only; cost.py counts them.
"""
import dataclasses

import numpy as np

import metal_port_ref as mp

F = np.float32
SIZE_HI = float(mp.SIZE_HI)
OUT_WINDOW = 5          # outside distance only matters up to GLOW_OUT = 4.5 cells


@dataclasses.dataclass(frozen=True)
class LiteOptions:
    dist: str = 'jfa'
    cap_frac: float = 0.13
    levels: object = 'all'
    colour_levels: object = 'all'
    colour_level: int = 0
    f16: bool = False
    region: object = None
    map_scale: int = 4

    def label(self):
        bits = [self.dist if self.dist != 'jfa' else 'draft-dist']
        if self.levels != 'all':
            bits.append(f'levels={self.levels}')
        if self.colour_levels != 'all':
            bits.append(f'colour_levels={self.colour_levels}')
        if self.colour_level:
            bits.append(f'colour@L{self.colour_level}')
        if self.f16:
            bits.append('f16')
        if self.region:
            bits.append(f'region{self.region}')
        bits.append(f'1/{self.map_scale}')
        return ' '.join(bits)


DRAFT = LiteOptions()


def store(a, o):
    """What a texture write keeps."""
    return a.astype(np.float16).astype(F) if o.f16 else a.astype(F)


def cap_cells(map_h, o):
    return int(np.ceil(o.cap_frac * map_h))


def top_level(map_size, o, levels=None):
    levels = o.levels if levels is None else levels
    sizes = mp.level_sizes(map_size)
    if levels == 'all':
        return len(sizes) - 1
    if levels == 'auto':
        cap = cap_cells(map_size[0], o)
        return min(len(sizes) - 1, int(np.ceil(np.log2(max(2 * cap, 1)))))
    return min(len(sizes) - 1, int(levels))


# --------------------------------------------------------------------------
# Distances
# --------------------------------------------------------------------------

def _row_distance(target, window):
    """Per row: |dx| to the nearest `target` cell within +-window (int),
    window + 1 when none. Frame border is not a target."""
    h, w = target.shape
    xs = np.arange(w)
    big = 1 << 20
    left = np.where(target, xs, -big)
    left = np.maximum.accumulate(left, axis=1)
    right = np.where(target, xs, big)
    right = np.minimum.accumulate(right[:, ::-1], axis=1)[:, ::-1]
    g = np.minimum(xs - left, right - xs)
    return np.minimum(g, window + 1)


def _column_pass(g, window):
    """min over |dy| <= window of g(y + dy)^2 + dy^2 (exact EDT inside the
    window, the second of the two separable passes). Returns sqrt or inf."""
    h, w = g.shape
    gg = np.where(g > window, np.inf, g.astype(np.float64) ** 2)
    best = gg.copy()
    for dy in range(1, window + 1):
        up = np.full_like(gg, np.inf); up[dy:] = gg[:-dy]
        dn = np.full_like(gg, np.inf); dn[:-dy] = gg[dy:]
        best = np.minimum(best, np.minimum(up, dn) + dy * dy)
    d = np.sqrt(best)
    return np.where(d <= window, d, np.inf)


def distances_sep(inside, cap):
    """(d, od) like k_distance, from two separable windowed passes."""
    h, w = inside.shape
    far = F(max(h, w))
    d = _column_pass(_row_distance(~inside, cap), cap)
    od = _column_pass(_row_distance(inside, OUT_WINDOW), OUT_WINDOW)
    d = np.where(inside, np.where(np.isfinite(d), d, far), 0).astype(F)
    od = np.where(~inside, np.where(np.isfinite(od), od, far), 0).astype(F)
    return np.stack([d, od], axis=2)


def jump_steps_capped(map_size, cap):
    step = 1 << int(np.ceil(np.log2(max(cap, 1))))
    steps = []
    while step >= 1:
        steps.append(step)
        step //= 2
    return steps


# --------------------------------------------------------------------------
# Pyramids
# --------------------------------------------------------------------------

def push_pull(level0, mode, top, stop_level, o):
    pyramid = [level0]
    for _ in range(top):
        pyramid.append(store(mp.k_push_down(pyramid[-1]), o))
    pulled = pyramid[-1]
    for L in range(top - 1, stop_level - 1, -1):
        pulled = store(mp.k_pull_up(pyramid[L], pulled, pulled.shape[:2], mode), o)
    return pulled


def final_map(colour, slope, distances, maxp, map_size, o):
    """k_final_map with the radius levels clamped to the pyramid we built and
    the colour read bilinearly when it was pulled only to a coarser level."""
    if colour.shape[:2] != tuple(map_size):
        colour = mp.bilinear(colour, colour.shape[:2], map_size)
    rl = min(mp.radius_levels(map_size), len(maxp))
    mw = min(mp.max_within_level(map_size[0]), len(maxp) - 1)
    return mp.k_final_map(colour, slope, distances, maxp, rl, mw)


# --------------------------------------------------------------------------
# Region skip
# --------------------------------------------------------------------------

def active_cells(c_any_cells, tile, reach):
    h, w = c_any_cells.shape
    th, tw = -(-h // tile), -(-w // tile)
    pad = np.zeros((th * tile, tw * tile), bool)
    pad[:h, :w] = c_any_cells > 0
    tiles = pad.reshape(th, tile, tw, tile).any(axis=(1, 3))
    r = min(-(-reach // tile), max(th, tw))
    p = np.pad(tiles, r)
    grown = np.zeros_like(tiles)
    for dy in range(-r, r + 1):
        for dx in range(-r, r + 1):
            grown |= p[r + dy:r + dy + th, r + dx:r + dx + tw]
    cells = np.repeat(np.repeat(grown, tile, 0), tile, 1)[:h, :w]
    return cells, float(grown.mean())


# --------------------------------------------------------------------------
# Map
# --------------------------------------------------------------------------

def build_map(signal, o, info=None):
    H, W = signal.shape[:2]
    s = o.map_scale
    map_size = (H // s, W // s)
    cells_a, cells_b = mp.k_coverage(signal.astype(F), s, map_size)
    if info is not None:
        info['clipped_cells'] = int((cells_a[..., 3] > 0).sum())
    if not (cells_a[..., 3] > 0).any():
        # Nothing clipped: the main kernel never reads the map (c_any = 0
        # everywhere), so every later pass can be skipped exactly.
        if info is not None:
            info['skipped'] = True
        return np.zeros(map_size + (4,), F)
    cells_a = store(cells_a, o)
    active = None
    if o.region:
        tile, reach_frac = o.region
        active, frac = active_cells(cells_a[..., 3], tile, int(np.ceil(reach_frac * map_size[0])))
        if info is not None:
            info['active_tiles'] = frac
    colour0, seeds = mp.k_prepare(cells_a, cells_b)
    if active is not None:
        colour0 = colour0 * active[..., None]
    colour0 = store(colour0, o)
    cap = cap_cells(map_size[0], o)
    if o.dist == 'jfa':
        for step in mp.jump_steps(map_size):
            seeds = mp.k_jump_flood(seeds, step)
        distances, _ = mp.k_distance(seeds, cells_b)
    elif o.dist == 'jfa_cap':
        for step in jump_steps_capped(map_size, cap):
            seeds = mp.k_jump_flood(seeds, step)
        distances, _ = mp.k_distance(seeds, cells_b)
    elif o.dist == 'sep':
        distances = distances_sep(cells_b[..., 0] > F(0.5), cap)
    else:
        raise ValueError(o.dist)
    distances = store(distances, o)
    top = top_level(map_size, o)
    maxp = [distances[..., 0].copy()]
    for _ in range(top):
        maxp.append(store(mp.k_max_down(maxp[-1]), o))
    slope0 = mp.k_ring_glow(cells_a, cells_b, distances)
    if active is not None:
        slope0 = slope0 * active[..., None]
    slope0 = store(slope0, o)
    ctop = top_level(map_size, o, o.colour_levels)
    colour = push_pull(colour0, 0, ctop, min(o.colour_level, ctop), o)
    slope = push_pull(slope0, 1, top, 0, o)
    m = final_map(colour, slope, distances, maxp, map_size, o)
    if active is not None:
        m = m * active[..., None]
    return store(m, o)


def recover(signal, engine, o=DRAFT, strength=1.0, info=None):
    H, W = signal.shape[:2]
    m = build_map(signal.astype(F), o, info)
    recovery = mp.bilinear(m, m.shape[:2], (H, W))
    out = mp.apply(signal.astype(F), recovery, engine, strength)
    return np.minimum(out, F(engine.out_peak * 4)), m
