"""Frame-to-frame checks for the lite plans (synthetic, 640x360).

1. moving lamps: study.py's sequence (warm lamp moving 0.4 px/frame, 12
   frames, new noise each frame), same three numbers as study.temporal.
2. fast lamp: the warm lamp moving 3 px/frame over 24 frames, so it crosses
   map tiles; region skip must not add steps.
3. lamp appears: 4 frames with nothing clipped, then the lamps. Frames with
   nothing clipped must skip every pass after coverage, and every frame must
   equal the draft (the skip needs no one-frame delay).
"""
import json
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'highlight-recovery'))
sys.path.insert(0, HERE)
import hr_core as hr  # noqa: E402
import lite  # noqa: E402
import synth  # noqa: E402

PLANS = {
    'draft': lite.LiteOptions(),
    'sep + f16': lite.LiteOptions(dist='sep', f16=True),
    'sep + f16 + region': lite.LiteOptions(dist='sep', f16=True, region=(4, 0.3)),
}


def sequence(speed, frames):
    seq = []
    for t in range(frames):
        truth, ids, objects = synth.lamps(shift=t * speed).build()
        seq.append((truth, ids, objects, synth.to_sdr(truth, seed=100 + t)))
    return seq


def flicker(eng, seq):
    lamp = [n for n, _ in seq[0][2]].index('warm lamp')
    res = {}
    for name, o in PLANS.items():
        errs, peaks = [], []
        for truth, ids, objects, sdr in seq:
            out, _ = lite.recover(sdr, eng, o)
            tgt = eng.target(truth)
            reg = (ids == lamp) & (sdr.max(axis=2) >= 0.97)
            le = np.log2(np.maximum(hr.luma(out[reg]), 1e-6) / np.maximum(hr.luma(tgt[reg]), 1e-6))
            errs.append(le.mean())
            peaks.append(np.log2(hr.luma(out[reg]).max()))
        errs, peaks = np.array(errs), np.array(peaks)
        res[name] = dict(meanAbsStep=float(np.abs(np.diff(errs)).mean()),
                         peakStep=float(np.abs(np.diff(peaks)).mean()),
                         meanAbsError=float(np.abs(errs).mean()))
    return res


def appears(eng):
    yy, xx = np.mgrid[0:synth.H, 0:synth.W].astype(float)
    frames = []
    for t in range(8):
        if t < 4:
            truth = (0.02 + 0.10 * (xx / synth.W))[..., None] * synth._colour([0.8, 0.9, 1.1])
            truth = hr.gaussian_blur(truth, 0.8)
        else:
            truth = synth.lamps(shift=0).build()[0]
        frames.append(synth.to_sdr(truth, seed=200 + t))
    out = []
    for t, sdr in enumerate(frames):
        a, _ = lite.recover(sdr, eng, PLANS['draft'])
        info = {}
        b, _ = lite.recover(sdr, eng, PLANS['sep + f16'], info=info)
        d = np.abs(np.log2(np.maximum(hr.luma(a), 1e-6) / np.maximum(hr.luma(b), 1e-6)))
        out.append(dict(frame=t, clippedCells=info.get('clipped_cells'), skipped=bool(info.get('skipped')),
                        maxStopsVsDraft=float(d.max())))
    return out


def main():
    eng = hr.Engine()
    res = dict(movingLamps=flicker(eng, sequence(0.4, 12)), fastLamp=flicker(eng, sequence(3.0, 24)),
               lampAppears=appears(eng))
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, 'temporal_results.json')
    with open(path, 'w') as fh:
        json.dump(res, fh, indent=1)
    print(json.dumps(res, indent=1))


if __name__ == '__main__':
    main()
