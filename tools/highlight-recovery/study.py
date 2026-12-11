"""Synthetic study: current engine vs a naive dome vs the recovery prototype.

Usage: python3 -I study.py [OUTPUT_DIR]   (writes results.json and RESULTS.md)

Per object (see synth.py for the classes), over the object's pixels whose
SDR largest channel is >= 0.97 (the clipped and nearly clipped area):
  lum     mean |log2(out / target)| of luminance (stops)
  dE      mean Delta E ITP against the target (BT.2124, 203-nit paper white)
  struct  Pearson correlation of log luminance, output against target, over
          the object's clipped pixels (0 for a flat output); for lights only
  plateau share of the object's clipped pixels within 0.02 stops of the
          object's brightest output pixel (a flat top is 1.0)
  signed  mean log2(out / target) (positive = too bright); the number to
          watch for graphics, where a brighter output is a false boost
Plus a ring check (2-6 px outside each clipped area) to catch rims or halos,
and a temporal check (a lamp moving 0.4 px per frame, new noise per frame).
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hr_core as hr  # noqa: E402
import synth  # noqa: E402

ENGINES = {
    'edr-4x': dict(peak_nits=1000, headroom=4.0, edr=True),     # `hdr` preset on a 4x EDR display
    'pq-1000': dict(peak_nits=1000, headroom=4.0, edr=False),   # PQ export to 1000 nits
}


def methods(engine):
    return {
        'current': lambda s: engine.base(s),
        'naive dome': lambda s: hr.naive_dome(s, engine),
        'hue only': lambda s: hr.recover(s, engine, use_dome=False)[0],
        'recovery': lambda s: hr.recover(s, engine)[0],
        'recovery, maps 1/2': lambda s: hr.recover(s, engine, map_scale=2)[0],
        'recovery, maps 1/4': lambda s: hr.recover(s, engine, map_scale=4)[0],
    }


def dilate(mask, r):
    m = mask.copy()
    for _ in range(r):
        p = np.pad(m, 1)
        m = p[1:-1, 1:-1] | p[:-2, 1:-1] | p[2:, 1:-1] | p[1:-1, :-2] | p[1:-1, 2:]
    return m


def object_metrics(out, target, sdr, ids, objects, paper_white):
    Lo, Lt = hr.luma(out), hr.luma(target)
    le = np.log2(np.maximum(Lo, 1e-6) / np.maximum(Lt, 1e-6))
    dE = hr.delta_e_itp(out, target, paper_white)
    near = sdr.max(axis=2) >= 0.97
    clipped = sdr.max(axis=2) >= 0.985
    rows = []
    for i, (name, cls) in enumerate(objects):
        if cls == 'background':
            continue
        reg = (ids == i) & near
        if reg.sum() < 3:
            continue
        cl = (ids == i) & clipped
        r = dict(object=name, cls=cls, pixels=int(reg.sum()),
                 lum=float(np.abs(le[reg]).mean()), dE=float(dE[reg].mean()),
                 signed=float(le[reg].mean()))
        if cl.sum() >= 3:
            a, b = np.log2(np.maximum(Lo[cl], 1e-6)), np.log2(np.maximum(Lt[cl], 1e-6))
            r['struct'] = float(np.corrcoef(a, b)[0, 1]) if a.std() > 1e-6 and b.std() > 1e-6 else 0.0
            r['plateau'] = float((a >= a.max() - 0.02).mean())
        ring = dilate(cl, 6) & ~dilate(cl, 2)
        if ring.sum():
            r['ring_lum'] = float(np.abs(le[ring]).mean())
        rows.append(r)
    return rows


def summarise(rows):
    out = {}
    for cls in ('light', 'sun', 'specular', 'broad', 'graphic'):
        rs = [r for r in rows if r['cls'] == cls]
        if not rs:
            continue
        wts = np.array([r['pixels'] for r in rs], float)
        agg = {k: float(np.average([r[k] for r in rs], weights=wts)) for k in ('lum', 'dE', 'signed')}
        for k in ('struct', 'plateau', 'ring_lum'):
            vals = [r[k] for r in rs if k in r]
            if vals:
                agg[k] = float(np.mean(vals))
        agg['objects'] = len(rs)
        out[cls] = agg
    return out


def temporal(engine, frames=12, speed=0.4):
    res = {}
    seq = []
    for t in range(frames):
        truth, ids, objects = synth.lamps(shift=t * speed).build()
        sdr = synth.to_sdr(truth, seed=100 + t)
        seq.append((truth, ids, objects, sdr))
    lamp = [n for n, _ in seq[0][2]].index('warm lamp')
    for name, fn in methods(engine).items():
        errs, peaks = [], []
        for truth, ids, objects, sdr in seq:
            out = fn(sdr)
            tgt = engine.target(truth)
            reg = (ids == lamp) & (sdr.max(axis=2) >= 0.97)
            le = np.log2(np.maximum(hr.luma(out[reg]), 1e-6) / np.maximum(hr.luma(tgt[reg]), 1e-6))
            errs.append(le.mean())
            peaks.append(np.log2(hr.luma(out[reg]).max()))
        errs = np.array(errs); peaks = np.array(peaks)
        res[name] = dict(mean_abs_step=float(np.abs(np.diff(errs)).mean()),
                         peak_step=float(np.abs(np.diff(peaks)).mean()),
                         mean_lum=float(np.abs(errs).mean()))
    return res


def main():
    out_dir = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__))
    results = {'engines': {}, 'notes': {
        'frames': f'{synth.W}x{synth.H}, 8-bit, noise 0.6 code, optical blur 0.8 px; gamma 2.4 decode',
        'target': 'engine curve to the clip, then one scene stop = one output stop, soft-capped at the output peak',
    }}
    for ename, ecfg in ENGINES.items():
        eng = hr.Engine(**ecfg)
        per_scene = {}
        allrows = {m: [] for m in methods(eng)}
        for sname, make in synth.SCENES.items():
            truth, ids, objects = make().build()
            sdr = synth.to_sdr(truth, seed=1)
            tgt = eng.target(truth)
            per_scene[sname] = {}
            for mname, fn in methods(eng).items():
                rows = object_metrics(fn(sdr), tgt, sdr, ids, objects, eng.paper_white)
                per_scene[sname][mname] = rows
                allrows[mname] += rows
        results['engines'][ename] = {
            'outputPeak': eng.out_peak,
            'headroomAboveClipStops': float(np.log2(eng.out_peak / eng.tone_expand(np.array(1.0)))),
            'byClass': {m: summarise(r) for m, r in allrows.items()},
            'objects': per_scene,
            'temporal': temporal(eng),
        }
    with open(os.path.join(out_dir, 'results.json'), 'w') as fh:
        json.dump(results, fh, indent=1)
    write_md(results, os.path.join(out_dir, 'RESULTS.md'))


def write_md(results, path):
    L = ['# Highlight recovery: synthetic results', '',
         'Generated by `study.py` (numbers below are copied from `results.json`).', '',
         f"Frames: {results['notes']['frames']}. Target: {results['notes']['target']}.", '']
    for ename, e in results['engines'].items():
        L += [f'## {ename} (output peak {e["outputPeak"]:.2f}x paper white, '
              f'{e["headroomAboveClipStops"]:.2f} stops above the clipped value)', '']
        L += ['| class | method | lum err (stops) | dE ITP | structure | plateau | signed | ring err |',
              '|---|---|---:|---:|---:|---:|---:|---:|']
        for cls in ('light', 'sun', 'specular', 'broad', 'graphic'):
            for m, by in e['byClass'].items():
                a = by.get(cls)
                if not a:
                    continue
                f = lambda k, fmt='{:.3f}': fmt.format(a[k]) if k in a else '-'
                L.append(f'| {cls} | {m} | {f("lum")} | {f("dE", "{:.2f}")} | {f("struct", "{:.2f}")} | '
                         f'{f("plateau", "{:.2f}")} | {f("signed", "{:+.3f}")} | {f("ring_lum")} |')
        L += ['', 'Temporal (warm lamp moving 0.4 px/frame, 12 frames, new noise each frame):', '',
              '| method | mean step of region error | mean step of peak (stops) | mean abs error |', '|---|---:|---:|---:|']
        for m, t in e['temporal'].items():
            L.append(f'| {m} | {t["mean_abs_step"]:.4f} | {t["peak_step"]:.4f} | {t["mean_lum"]:.3f} |')
        L.append('')
    with open(path, 'w') as fh:
        fh.write('\n'.join(L) + '\n')


if __name__ == '__main__':
    main()
