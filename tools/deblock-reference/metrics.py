"""The design doc's flat-area metrics, on stored luma in 8-bit code units.

The design computes them on output luma in PQ code space (scripts/deblock_metrics.py on the Mac, plan Task 5).
Here they run on the deblocked stored luma, before the tone curve: the curve is monotonic and smooth, so the
ranking of variants is the same, and the thresholds read directly as codes (a staircase step is 1 code).
Function names follow plan Task 5 so the two can be compared.
"""
import numpy as np


def flat_mask(src, group=32, range_codes=1.0):
    """True where the pixel's aligned group x group source block has max - min <= range_codes."""
    src = np.asarray(src, dtype=np.float64)
    h, w = src.shape
    hg, wg = -(-h // group), -(-w // group)
    pad = np.full((hg * group, wg * group), np.nan)
    pad[:h, :w] = src
    blocks = pad.reshape(hg, group, wg, group)
    span = np.nanmax(blocks, axis=(1, 3)) - np.nanmin(blocks, axis=(1, 3))
    flat = span <= range_codes
    return np.repeat(np.repeat(flat, group, axis=0), group, axis=1)[:h, :w]


def box_mean(y, size=49):
    """size x size box mean with the window cut at the frame edges (mean of the real pixels it covers)."""
    y = np.asarray(y, dtype=np.float64)
    r = size // 2
    h, w = y.shape
    integral = np.zeros((h + 1, w + 1))
    integral[1:, 1:] = y.cumsum(0).cumsum(1)
    y0 = np.clip(np.arange(h) - r, 0, h)[:, None]
    y1 = np.clip(np.arange(h) + r + 1, 0, h)[:, None]
    x0 = np.clip(np.arange(w) - r, 0, w)[None, :]
    x1 = np.clip(np.arange(w) + r + 1, 0, w)[None, :]
    total = integral[y1, x1] - integral[y0, x1] - integral[y1, x0] + integral[y0, x0]
    return total / ((y1 - y0) * (x1 - x0))


def flat_residual(y, mask, size=49):
    """Metric 1 (and 3 with the non-flat mask): std of (y - 49x49 box mean) inside the mask."""
    if not mask.any():
        return float('nan')
    return float(np.std((np.asarray(y, dtype=np.float64) - box_mean(y, size))[mask]))


def _pairs(y, mask):
    """Adjacent differences (horizontal then vertical) where both pixels are in the mask, with their grid coordinate."""
    y = np.asarray(y, dtype=np.float64)
    dx = np.abs(np.diff(y, axis=1))
    dy = np.abs(np.diff(y, axis=0))
    mx = mask[:, 1:] & mask[:, :-1]
    my = mask[1:, :] & mask[:-1, :]
    gx = np.broadcast_to(np.arange(1, y.shape[1])[None, :], dx.shape)  # boundary between x-1 and x
    gy = np.broadcast_to(np.arange(1, y.shape[0])[:, None], dy.shape)
    return np.concatenate([dx[mx], dy[my]]), np.concatenate([gx[mx], gy[my]])


def grid_step_ratio(y, mask, threshold=0.5, period=16):
    """Metric 2: share of adjacent differences above threshold on grid lines (coordinate = 0 mod period) divided by
    the share off them. Returns (ratio, on-grid count, on-grid share, off-grid share). With no off-grid steps the
    ratio is inf when there are on-grid steps and 1.0 when there are none."""
    diffs, coords = _pairs(y, mask)
    on = coords % period == 0
    steps = diffs > threshold
    on_share = float(steps[on].mean()) if on.any() else 0.0
    off_share = float(steps[~on].mean()) if (~on).any() else 0.0
    on_count = int(steps[on].sum())
    if off_share > 0:
        ratio = on_share / off_share
    else:
        ratio = float('inf') if on_count else 1.0
    return ratio, on_count, on_share, off_share


def temporal(frames, masks):
    """Metric 4: mean |y(t) - y(t-1)| inside the flat mask (both frames' masks), over all frame pairs."""
    total, count = 0.0, 0
    for t in range(1, len(frames)):
        m = masks[t] & masks[t - 1]
        d = np.abs(np.asarray(frames[t], dtype=np.float64) - frames[t - 1])[m]
        total += d.sum()
        count += d.size
    return total / count if count else float('nan')


def max_added_step(y, src, mask):
    """The design's seam requirement: the largest adjacent output difference inside the flat mask, over pairs whose
    source codes are equal, so any step there was added by the filter (a level switch, the edge of the acted area).
    Must stay <= 0.25 code when on. Staircase steps themselves are judged by grid_step_ratio."""
    y = np.asarray(y, dtype=np.float64)
    src = np.asarray(src, dtype=np.float64)
    out = []
    for axis in (0, 1):
        d = np.abs(np.diff(y, axis=axis))
        s = np.abs(np.diff(src, axis=axis))
        m = (mask[1:, :] & mask[:-1, :]) if axis == 0 else (mask[:, 1:] & mask[:, :-1])
        sel = m & (s == 0)
        if sel.any():
            out.append(d[sel].max())
    return float(max(out)) if out else 0.0
