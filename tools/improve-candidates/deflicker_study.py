"""Low-frequency deflicker for low-bitrate sources: does smoothing only the coarse (32 px) brightness of the decoded
SDR frame over time remove codec "pumping" without lagging real changes?

Same synthetic sky and VP9 constant-quality ladder as ladder_study.py. Per frame, on the decoded 8-bit Y plane:
  L_t   = 32 px box mean of Y (the coarse picture)
  S_t   = per-pixel temporal estimate of L: S_t = S_{t-1} + k (L_t - S_{t-1}), restarted where |L_t - S_{t-1}| > reset
          (a real change: cut, flash, fast motion) so real changes pass at once
  Y'_t  = Y_t + clamp(S_t - L_t, +-limit)      (only the coarse part moves; detail and edges are untouched)
Then v10 + presentation at H=2.0 as in ladder_study.py. Measures, in on-screen 10-bit PQ codes over the sky:
  flicker   as in ladder_study.py (low-frequency change frame to frame, minus the uncompressed source's)
  error     mean |box32(output) - box32(output of the uncompressed source)|: how far the coarse picture is from the
            source's; deflicker must lower flicker without raising this
Also a 'step' sequence: the same sky whose brightness jumps by 6 codes at frame 12 (a lighting change), to check
that the reset passes real changes (reports the error on frames 12-15).

Run: python3 -I tools/improve-candidates/deflicker_study.py  (writes deflicker_results.json)
"""
import json
import os
import sys
import tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import ladder_study as L  # noqa: E402

CRFS = [30, 48, 56, 63]
SETTINGS = {'off': None, 'k0.25 r2 l2': (0.25, 2.0, 2.0), 'k0.5 r2 l2': (0.5, 2.0, 2.0),
            'k0.25 r3 l3': (0.25, 3.0, 3.0)}


def deflicker(yuv, setting):
    if setting is None:
        return yuv
    k, reset, limit = setting
    out, s = [], None
    for y, u, v in yuv:
        low = L.box(y, 32)
        if s is None:
            s = low.copy()
        else:
            d = low - s
            s = np.where(np.abs(d) > reset, low, s + k * d)
        out.append((y + np.clip(s - low, -limit, limit), u, v))
    return out


def screen(yuv):
    return [L.screen_pq(L.to_rgb(*f)) for f in yuv]


def coarse_error(a, b, frames=None):
    idx = range(len(a)) if frames is None else frames
    m = L.MARGIN
    return float(np.mean([np.abs(L.box(a[i]) - L.box(b[i]))[m:-m, m:-m].mean() for i in idx]))


def stepped(frames, at=12, codes=6):
    return [np.clip(f.astype(int) + (codes if i >= at else 0), 0, 255).astype(np.uint8) for i, f in enumerate(frames)]


def run(frames, label, results, work, step_frames=None):
    src = screen(L.source_yuv(frames))
    src_flicker = L.measure(src)['flicker_raw']
    for crf in CRFS:
        yuv, bpp = L.encode_decode(frames, crf, work)
        for name, setting in SETTINGS.items():
            out = screen(deflicker(yuv, setting))
            r = L.measure(out, src_flicker)
            r.pop('banding')
            r.update(sequence=label, crf=crf, bpp=bpp, setting=name, error=coarse_error(out, src))
            if step_frames:
                r['error_after_step'] = coarse_error(out, src, step_frames)
            results.append(r)
            extra = f" after-step {r['error_after_step']:.3f}" if step_frames else ''
            print(f"{label:5s} crf {crf} bpp {bpp:.4f} {name:12s} flicker {r['flicker']:+.4f} "
                  f"error {r['error']:.3f}{extra}", flush=True)


def main():
    frames = L.make_source()
    results = []
    with tempfile.TemporaryDirectory() as work:
        run(frames, 'sky', results, work)
        run(stepped(frames), 'step', results, work, step_frames=range(12, 16))
    json.dump(results, open(os.path.join(HERE, 'deflicker_results.json'), 'w'), indent=1)


if __name__ == '__main__':
    main()
