"""Accuracy of the lite variants on the synthetic scenes of highlight-recovery.

For each variant: the study's per-class errors against the target (same
metric as tools/highlight-recovery/study.py: mean |log2 out/target| of
luminance in stops over each object's near-clipped pixels, Delta E ITP, signed
error for graphics = false boost), and the difference from the Metal draft at
the same map scale over pixels with any clipped channel (mean and max |log2|
luminance difference, mean Delta E ITP).
"""
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'highlight-recovery'))
sys.path.insert(0, HERE)
import hr_core as hr  # noqa: E402
import lite  # noqa: E402
import study  # noqa: E402
import synth  # noqa: E402

ENGINES = {'edr-4x': dict(peak_nits=1000, headroom=4.0, edr=True),
           'pq-1000': dict(peak_nits=1000, headroom=4.0, edr=False)}

_cache = {}


def scenes():
    if 'scenes' not in _cache:
        out = {}
        for name, make in synth.SCENES.items():
            truth, ids, objects = make().build()
            out[name] = (truth, ids, objects, synth.to_sdr(truth, seed=1))
        _cache['scenes'] = out
    return _cache['scenes']


def draft_output(engine_name, scale):
    key = ('draft', engine_name, scale)
    if key not in _cache:
        eng = hr.Engine(**ENGINES[engine_name])
        _cache[key] = {n: lite.recover(s[3], eng, lite.LiteOptions(map_scale=scale))[0]
                       for n, s in scenes().items()}
    return _cache[key]


def evaluate(o, engine_name='edr-4x'):
    eng = hr.Engine(**ENGINES[engine_name])
    draft = draft_output(engine_name, o.map_scale)
    rows, dl, dmax, de, n = [], 0.0, 0.0, 0.0, 0
    infos = {}
    for name, (truth, ids, objects, sdr) in scenes().items():
        info = {}
        out, _ = lite.recover(sdr, eng, o, info=info)
        infos[name] = info
        rows += study.object_metrics(out, eng.target(truth), sdr, ids, objects, eng.paper_white)
        any_clip = hr.smoothstep(0.93, 0.985, sdr).max(axis=2) > 0
        a, b = hr.luma(out[any_clip]), hr.luma(draft[name][any_clip])
        diff = np.abs(np.log2(np.maximum(a, 1e-6) / np.maximum(b, 1e-6)))
        dl += diff.sum(); n += diff.size; dmax = max(dmax, float(diff.max()))
        de += hr.delta_e_itp(out[any_clip], draft[name][any_clip], eng.paper_white).sum()
    by = study.summarise(rows)
    return dict(label=o.label(), options=o.__dict__.copy(), engine=engine_name, byClass=by,
                vsDraft=dict(meanStops=dl / n, maxStops=dmax, meanDE=de / n), info=infos)


def short(r):
    b = r['byClass']
    v = r['vsDraft']
    return (f"{r['label']:<44} light {b['light']['lum']:.3f} spec {b['specular']['lum']:.3f} "
            f"sun {b['sun']['lum']:.3f} graphic {b['graphic']['signed']:+.3f} | vs draft mean "
            f"{v['meanStops']:.4f} max {v['maxStops']:.3f} dE {v['meanDE']:.2f}")


if __name__ == '__main__':
    for sc in (1, 4):
        for o in [lite.LiteOptions(map_scale=sc),
                  lite.LiteOptions(map_scale=sc, dist='sep'),
                  lite.LiteOptions(map_scale=sc, levels='auto'),
                  lite.LiteOptions(map_scale=sc, dist='jfa_cap')]:
            print(short(evaluate(o)))
