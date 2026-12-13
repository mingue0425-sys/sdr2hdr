"""Synthetic scene events for the scene-cut study (scene_cut_study.py): cuts, cross-fades, fades through black,
flashes, lightning, a subtitle, and slow or fast brightness changes, on the round 4 sky (synthetic.make_sequence).

Each event is a list of per-frame settings: which picture (A, B or a mix), a photometric change applied to the
grain-free picture about black (16 + g (t - 16) + o), a regional brightening (lightning), content shifted sideways
(a jump cut on the same sky) and an overlay (subtitle). The result is coded intra, or inter for pans (blocks kept
from the previous decoded picture where close enough, as synthetic._inter does), and grain is added after decoding,
so the same call with grain_std=0 gives the same pictures without grain. Each event also names the frames where a
restart is right ('cuts'; an oracle restarts exactly there) and the frames it spans ('span').
"""
import numpy as np

import metrics
import synthetic

AT = 12
FRAMES = 32
BLACK = 16.0


def _frame(**kw):
    return dict(dict(b=0.0, g=1.0, o=0.0, flash=0.0, shift=0.0, subtitle=False), **kw)


def _ramp(f, start, frames):
    """0 before start, rising linearly to 1 at start + frames - 1 (inclusive), 1 after."""
    return float(np.clip((f - start + 1) / frames, 0.0, 1.0))


def events(at=AT, frames=FRAMES):
    """name -> (per-frame settings, cuts, span (first, last frame of the event))."""
    f = range(frames)
    e = {}
    e['none'] = ([_frame() for i in f], [], (at, at))
    e['cut'] = ([_frame(b=float(i >= at)) for i in f], [at], (at, at))
    e['cut, same sky +0.5 code'] = ([_frame(o=0.5 * (i >= at)) for i in f], [at], (at, at))
    e['jump cut, same sky 200 px'] = ([_frame(shift=200.0 * (i >= at)) for i in f], [at], (at, at))
    e['cross-fade 8'] = ([_frame(b=_ramp(i, at, 9)) for i in f], [], (at, at + 7))
    e['cross-fade 16'] = ([_frame(b=_ramp(i, at, 17)) for i in f], [], (at, at + 15))
    out, black, back = range(at, at + 8), range(at + 8, at + 12), range(at + 12, at + 20)

    def through_black(i, to_b):
        if i in out:
            return _frame(g=1.0 - (i - at + 1) / 8.0)
        if i in black:
            return _frame(g=0.0, b=float(to_b))
        if i in back:
            return _frame(g=(i - at - 11) / 8.0, b=float(to_b))
        return _frame(b=float(to_b and i >= at + 12))
    e['fade to black and back'] = ([through_black(i, False) for i in f], [], (at, at + 19))
    e['fade to black, cut, fade in'] = ([through_black(i, True) for i in f], [at + 12], (at, at + 19))
    e['camera flash (1 frame)'] = ([_frame(g=1.6, o=25.0) if i == at else _frame() for i in f], [], (at, at))
    e['lightning (3 frames)'] = ([_frame(flash={at: 45.0, at + 1: 15.0, at + 2: 35.0}.get(i, 0.0)) for i in f], [],
                                 (at, at + 2))
    e['subtitle on and off'] = ([_frame(subtitle=at <= i < at + 12) for i in f], [], (at, at + 12))
    e['slow brightening 0.3/frame'] = ([_frame(o=0.3 * max(i - at + 1, 0)) for i in f], [], (at, frames - 1))
    e['exposure ramp 3 codes/frame'] = ([_frame(o=3.0 * min(max(i - at + 1, 0), 8)) for i in f], [], (at, at + 7))
    e['gain ramp 4%/frame'] = ([_frame(g=1.04 ** min(max(i - at + 1, 0), 8)) for i in f], [], (at, at + 7))
    return e


def _subtitle(height, width, rng):
    """Two lines of white 'letters' with a dark outline, lower middle of the frame: (mask of the box, value map)."""
    top, left, lh, cw = height - 130, width // 2 - 300, 44, 26
    val = np.full((height, width), np.nan)
    for line in range(2):
        y0 = top + line * (lh + 12)
        for c in range(23):
            if rng.random() < 0.15:
                continue
            x0 = left + c * cw
            glyph = np.zeros((lh, cw - 4), dtype=bool)
            for _ in range(3):           # three strokes per letter
                if rng.random() < 0.5:
                    r = rng.integers(4, lh - 8)
                    glyph[r:r + 5, 2:-2] = True
                else:
                    q = rng.integers(2, cw - 10)
                    glyph[4:-4, q:q + 5] = True
            outline = np.zeros_like(glyph)
            for dy in (-2, 0, 2):
                for dx in (-2, 0, 2):
                    outline |= np.roll(np.roll(glyph, dy, 0), dx, 1)
            block = val[y0:y0 + lh, x0:x0 + cw - 4]
            block[outline] = 20.0
            block[glyph] = 235.0
    box = np.zeros((height, width), dtype=bool)
    box[top - 4:top + 2 * lh + 20, left - 4:left + 23 * cw + 4] = True
    return box, val


def make_event(name, height=720, width=1280, frames=FRAMES, at=AT, seed=7, grain_std=0.2, pan=0.0, codec='intra'):
    """(sources, truths, skies, cuts, span) for the named event; see the module docstring."""
    settings, cuts, span = events(at, frames)[name]
    rng = np.random.default_rng(seed)
    fields_a = (rng.uniform(-2, 2, size=(height, width)), rng.uniform(-0.5, 0.5, size=(height, width)))
    rng_b = np.random.default_rng(synthetic.SCENE_B['seed'])
    fields_b = (rng_b.uniform(-2, 2, size=(height, width)), rng_b.uniform(-0.5, 0.5, size=(height, width)))
    noise_rng = np.random.default_rng(seed + 1000)
    sub_box, sub_val = _subtitle(height, width, np.random.default_rng(seed + 2000))
    yy, xx = np.mgrid[0:height, 0:width].astype(np.float64)
    light = np.clip(1.2 - yy / 400.0, 0.0, 1.0) * (0.6 + 0.4 * np.sin(xx / 300.0))
    sources, truths, skies = [], [], []
    reference = None
    for i, s in enumerate(settings):
        yc, xc = synthetic._content(height, width, i, pan, 1.0)
        xc = xc - s['shift']
        ta, ma = synthetic._scene_truth(yc, xc, i, fields_a)
        tb, mb = synthetic._scene_truth(yc, xc, i, fields_b, plateau=synthetic.SCENE_B['plateau'],
                                        level=synthetic.SCENE_B['level'], flip=synthetic.SCENE_B['flip'],
                                        offset=synthetic.SCENE_B['offset'])
        t = (1.0 - s['b']) * ta + s['b'] * tb
        t = BLACK + s['g'] * (t - BLACK) + s['o'] + s['flash'] * light
        detail = np.zeros((height, width), dtype=bool)
        for m in ([ma] if s['b'] == 0 else [mb] if s['b'] == 1 else [ma, mb]):
            detail |= m['texture'] | m['edge3'] | m['edge2'] | m['grain']
        if s['subtitle']:
            t = np.where(np.isnan(sub_val), t, sub_val)
        detail |= sub_box                       # the subtitle area is never sky (same mask with it on and off)
        t = np.clip(t, 0, 255)
        noise = noise_rng.normal(0.0, grain_std, size=(height, width)) if grain_std > 0 else None
        if codec == 'inter' and reference is not None and i not in cuts:
            def vectors(y, x):
                return 0, int(round(pan))
            src, reference = synthetic._inter(t, reference, vectors, height, width, noise)
        else:
            src, reference = synthetic._intra(t, height, width, noise)
        sky = ~detail
        sky &= metrics.box_mean((~sky).astype(np.float64), 33) == 0
        sources.append(src)
        truths.append(t)
        skies.append(sky)
    return sources, truths, skies, cuts, span
