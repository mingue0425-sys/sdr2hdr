"""Measurements on the HDR output, in Delta E ITP (BT.2124; 1 = just noticeable under ideal viewing)."""
import numpy as np
import hdr_model as hm


def output(y, cb, cr, preset):
    return hm.ictcp(hm.to_bt2020_nits(y, cb, cr, preset))


SPAN = 4


def adjacent(ict, mask, chroma_only=False, span=SPAN):
    """Delta E ITP between pixels span apart (horizontal and vertical) where both are in mask, with the grid
    coordinate of the gap's middle. span 4 (2 chroma px) so a bilinear-spread step counts at its full height: at
    normal viewing a 1-2 px ramp reads as the same contour as a hard step."""
    s = span
    dx = hm.delta_itp(ict[:, s:], ict[:, :-s], chroma_only)
    dy = hm.delta_itp(ict[s:, :], ict[:-s, :], chroma_only)
    mx = mask[:, s:] & mask[:, :-s]
    my = mask[s:, :] & mask[:-s, :]
    gx = np.broadcast_to(np.arange(s // 2, ict.shape[1] - s + s // 2)[None, :], dx.shape)
    gy = np.broadcast_to(np.arange(s // 2, ict.shape[0] - s + s // 2)[:, None], dy.shape)
    return np.concatenate([dx[mx], dy[my]]), np.concatenate([gx[mx], gy[my]])


def report(out, ref, mask, grid=16):
    """Error against the reference output and the size of neighbour steps beyond the reference's own.
    grid: luma period of the chroma block grid (16 = 8 chroma px; 32-px blocks also sit on it)."""
    err = hm.delta_itp(out, ref)[mask]
    errc = hm.delta_itp(out, ref, chroma_only=True)[mask]
    steps, coords = adjacent(out, mask)
    ref_steps, _ = adjacent(ref, mask)
    excess = steps - ref_steps
    csteps, _ = adjacent(out, mask, chroma_only=True)
    cref, _ = adjacent(ref, mask, chroma_only=True)
    cex = csteps - cref
    big = excess > 1.0
    on = coords % grid == 0
    return {
        'err_mean': float(err.mean()),
        'err_p95': float(np.percentile(err, 95)),
        'err_chroma_p95': float(np.percentile(errc, 95)),
        'step_max': float(excess.max()),
        'step_p999': float(np.percentile(excess, 99.9)),
        'steps_over_1_per_mpx': float(big.sum() / mask.sum() * 1e6),  # pairs per Mpx of mask
        'steps_over_2_per_mpx': float((excess > 2.0).sum() / mask.sum() * 1e6),
        'chroma_step_max': float(cex.max()),
        'chroma_steps_over_1_per_mpx': float((cex > 1.0).sum() / mask.sum() * 1e6),
        'on_grid_share_of_big': float(big[on].sum() / max(big.sum(), 1)),
    }


def added_step(before, after, mask=None):
    """The luma design's seam rule on one chroma plane (metrics.max_added_step): the largest neighbour difference in
    the output over pairs whose source codes are equal, so any step there was added by the filter. In codes; the
    luma limit is 0.25."""
    before = np.asarray(before, dtype=np.float64)
    after = np.asarray(after, dtype=np.float64)
    mask = np.ones(before.shape, bool) if mask is None else mask
    out = [0.0]
    for axis in (0, 1):
        d = np.abs(np.diff(after, axis=axis))
        s = np.abs(np.diff(before, axis=axis))
        m = (mask[1:, :] & mask[:-1, :]) if axis == 0 else (mask[:, 1:] & mask[:, :-1])
        sel = m & (s == 0)
        if sel.any():
            out.append(float(d[sel].max()))
    return max(out)


def detail_energy(c, mask, size=5):
    """Std of a chroma plane minus its size x size box mean inside mask: how much fine colour detail is there."""
    c = np.asarray(c, dtype=np.float64)
    pad = np.pad(c, size // 2, mode='edge')
    h, w = c.shape
    acc = np.zeros_like(c)
    for dy in range(size):
        for dx in range(size):
            acc += pad[dy:dy + h, dx:dx + w]
    return float(np.std((c - acc / size ** 2)[mask]))
