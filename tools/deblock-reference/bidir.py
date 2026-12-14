"""Offline mode (UPGRADE_OPTIONS O2): the round 4 temporal deblock (motion.py) with future frames as well as past
ones, and bit-depth expansion of 8-bit sources before the HDR stretch.

Past only (round 4). Per frame t the running average A_f(t) holds frame t and the frames before it, moved onto
frame t by the motion candidates. After a cut, a seek or the first frame it holds one frame, and it reaches its
full depth only after about 8 frames (alpha 1/8), so the start of every shot has a noisier average and a correction
that is still fading in.

Future frames (this file). A second MotionDeblock runs the clip backwards, so its average A_b(t) holds frame t and
the frames after it, moved onto frame t the same way (the motion search does not care about direction). Per 8x8
cell the two are mixed with weights from the noise each one still carries (its `variance`, the share of one
frame's noise left in the average):

    p = (1 / V_f) / (1 / V_f + 1 / V_b),  q = 1 - p
    A(t)   = p A_f(t) + q A_b(t)
    V(t)   = (p a_f + q a_b)^2 + p^2 (V_f - a_f^2) + q^2 (V_b - a_b^2)

a_f, a_b being the weight each average gave frame t itself (both hold it, so its share is added once, not twice;
the rest of the two averages is independent). Steady state with alpha 1/8: V 0.067 past only, 0.035 both ways, a
little better than doubling the frames of one side. At a cut the side that has just restarted carries V = 1 and
the other side takes over, so the frames before a cut are averaged with the frames before them and the frames
after it with the frames after them, from the first frame on. The count of frames behind the cell (for the
fade-in) is n_f + n_b - 1, so a cell right after a cut has the full correction at once.

The frame's output is then exactly round 4's (_output: the cells gate on A with the noise allowance, the held
smooth value, the correction measured from round(A), clamp 1 code) on the mixed state; the hold runs forward and
restarts at the forward pass's cuts.

Cost (offline): two update passes instead of one (motion search, cell statistics) and one output pass, so about
1.6x the past-only work per frame; memory for the backward states of the whole clip, or of a chunk: one
average per pixel (2 bytes as half) plus five floats per 8x8 cell, about 19 MB per 4K frame,
so about 0.9 GB for a 48-frame chunk (process the clip in overlapping chunks; a chunk boundary only shortens the
backward history of its last frames).

Bit-depth expansion. An 8-bit source has one code per luma step, which the HDR stretch spreads over several output
steps. Three ways to recover the sub-code value before the stretch, all clamped to the source code +-0.5 (the true
value lies inside the quantisation interval):
- dequantize_spatial: patch 05 (sdr2hdr-engine-patches/05-dequantize-before-expansion.metal), a range-gated 5x5
  mean of the frame, neighbours within range_codes counting fully and fading out by range_codes + 0.5.
- dequantize_temporal: the motion-compensated average itself (past only, or both ways): where grain or dither
  moves from frame to frame, the average of N frames carries the sub-code level. A clean, still picture gives
  the same code in every frame, so this adds nothing there.
- dequantize_combined: the temporal average where it has settled (its cell noise allows it), the spatial gate
  elsewhere.
"""
import numpy as np

from motion import MotionDeblock
from temporal import expand

STATE = ('average', 'variance', 'noise', 'noise_count', 'count')


class _Recorder(MotionDeblock):
    """MotionDeblock's update without its output: step() returns the state after frame y."""

    def step(self, y, cut=False):
        y = np.asarray(y, dtype=np.float64)
        restarted = self.average is None or cut or self.average.shape != y.shape
        if restarted:
            if self.average is not None:
                self.cuts.append(len(self.reset_share))
            self.reset_share.append(1.0)
            self.vectors.append((0, 0))
            self.moved_share.append(0.0)
            self._restart(y)
        else:
            if self._update(y) is None:   # a cut found by the update: it restarted
                restarted = True
        snap = {k: np.array(getattr(self, k), copy=True) for k in STATE}
        snap['restarted'] = restarted
        return snap


def own_weight(state, alpha):
    """Per cell: the weight the average gave the frame it was taken on (1 after a reset or restart)."""
    return np.maximum(alpha, 1.0 / np.maximum(state['count'], 1.0))


def combine(f, b, alpha):
    """The mixed state of a forward and a backward state for the same frame (module docstring)."""
    vf, vb = f['variance'], b['variance']
    af, ab = own_weight(f, alpha), own_weight(b, alpha)
    p = (1.0 / vf) / (1.0 / vf + 1.0 / vb)
    q = 1.0 - p
    shape = f['average'].shape
    pp = expand(p, shape)
    out = {
        'average': pp * f['average'] + (1.0 - pp) * b['average'],
        'variance': (p * af + q * ab) ** 2 + p * p * np.maximum(vf - af * af, 0.0) + q * q * np.maximum(vb - ab * ab,
                                                                                                         0.0),
        'noise': np.sqrt(p * f['noise'] ** 2 + q * b['noise'] ** 2),
        'noise_count': np.maximum(f['noise_count'], b['noise_count']),
        'count': f['count'] + b['count'] - 1.0,
        'restarted': f['restarted'],
        'weight_forward': p,
    }
    return out


class BidirectionalDeblock:
    """Offline temporal deblock over a whole sequence (or chunk). mode 'both' mixes the forward and backward
    averages; 'past' is round 4 run through the same code (identical to MotionDeblock frame by frame); 'future'
    the backward average alone (a check). kw: MotionDeblock's options (variant, alpha, ...)."""

    def __init__(self, mode='both', **kw):
        assert mode in ('both', 'past', 'future')
        self.mode = mode
        self.kw = dict({'variant': '128'}, **kw)
        assert not self.kw.get('hold_follows'), 'the output pass has no motion candidates of its own'
        self.states = []
        self.forward = None
        self.backward = None

    def states_for(self, frames, cuts=()):
        cuts = set(cuts)
        fwd = _Recorder(**self.kw)
        f_states = [fwd.step(y, cut=(t in cuts)) for t, y in enumerate(frames)]
        self.forward = fwd
        if self.mode == 'past':
            return f_states
        bwd = _Recorder(**self.kw)
        n = len(frames)
        # Backwards, a cut at t (between t-1 and t) is met between frame t and frame t-1.
        b_states = [None] * n
        for t in range(n - 1, -1, -1):
            b_states[t] = bwd.step(frames[t], cut=(t + 1) in cuts)
        self.backward = bwd
        if self.mode == 'future':
            for t in range(n):
                b_states[t]['restarted'] = f_states[t]['restarted']
            return b_states
        alpha = fwd.alpha
        return [combine(f, b, alpha) for f, b in zip(f_states, b_states)]

    def run(self, frames, cuts=()):
        states = self.states_for(frames, cuts)
        out_filter = MotionDeblock(**self.kw)
        out_filter._candidates = [None]   # the hold reads candidates only with hold_follows (off by default)
        outputs = []
        for t, (y, s) in enumerate(zip(frames, states)):
            y = np.asarray(y, dtype=np.float64)
            for k in STATE:
                setattr(out_filter, k, s[k])
            pick = None if s['restarted'] else np.zeros(y.shape, dtype=np.int8)
            if s['restarted']:
                out_filter.held = None
            outputs.append(out_filter._output(y, pick))
        self.states = states
        self.output_filter = out_filter
        return outputs


# --- bit-depth expansion ---------------------------------------------------------------------------------------------

def dequantize_spatial(y, range_codes=1.5, radius=2):
    """Patch 05's dequantizedLuma at strength 1, in source codes: range-gated (2 radius + 1)^2 mean, clamped to
    +-0.5 code."""
    y = np.asarray(y, dtype=np.float64)
    h, w = y.shape
    pad = np.pad(y, radius, mode='edge')
    total = np.zeros_like(y)
    weights = np.zeros_like(y)
    for dy in range(-radius, radius + 1):
        for dx in range(-radius, radius + 1):
            v = pad[radius + dy:radius + dy + h, radius + dx:radius + dx + w]
            wgt = np.clip(range_codes + 0.5 - np.abs(v - y), 0.0, 1.0)
            total += wgt * v
            weights += wgt
    smoothed = total / np.maximum(weights, 1.0)
    return np.clip(smoothed, y - 0.5, y + 0.5)


def dequantize_temporal(y, state, settle=0.25):
    """The motion-compensated average as the frame's value, clamped to +-0.5 code, faded in by how settled the
    cell's average is: weight 1 when the noise share left in it is <= settle, 0 at 1 (a cell just reset)."""
    y = np.asarray(y, dtype=np.float64)
    v = expand(np.clip((1.0 - state['variance']) / (1.0 - settle), 0.0, 1.0), y.shape)
    a = np.clip(state['average'], y - 0.5, y + 0.5)
    return y + v * (a - y)


def dequantize_combined(y, state, settle=0.25, range_codes=1.5):
    """The temporal average where it has settled, the spatial gate elsewhere, and the spatial gate on top of the
    temporal value (the average still carries the staircase of a clean picture)."""
    t = dequantize_temporal(y, state, settle)
    s = dequantize_spatial(t, range_codes)
    return np.clip(s, np.asarray(y, dtype=np.float64) - 0.5, np.asarray(y, dtype=np.float64) + 0.5)
