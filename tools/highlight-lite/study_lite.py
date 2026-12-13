"""Run every lite variant on the synthetic scenes and write results.json.

    python3 -I study_lite.py [OUTPUT_DIR]      (about 2 minutes on 4 cores)

Frames are highlight-recovery's synthetic scenes (640x360). The 4K draft's
maps are 1/4 of the frame, so 'map 1/4' here is the 4K stand-in (as in
docs/HIGHLIGHT_RECOVERY_METAL.md); 1/2 and 1/1 are listed for reference.
"""
import json
import multiprocessing
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import evaluate as ev  # noqa: E402
import lite  # noqa: E402

L = lite.LiteOptions
VARIANTS = [
    ('draft', L()),
    ('capped jump flood (8 of 11 steps at 4K)', L(dist='jfa_cap')),
    ('separable distance', L(dist='sep')),
    ('separable distance + 16-bit', L(dist='sep', f16=True)),
    ('separable + 16-bit + region skip, reach 0.3 h', L(dist='sep', f16=True, region=(4, 0.3))),
    ('separable + 16-bit + region skip, reach 0.13 h', L(dist='sep', f16=True, region=(4, 0.13))),
    ('separable + geometry pyramids cut at 2 x cap', L(dist='sep', levels='auto')),
    ('colour pyramid cut at level 6', L(colour_levels=6)),
    ('colour pyramid cut at level 5', L(colour_levels=5)),
    ('colour map at half the map resolution', L(dist='sep', colour_level=1)),
    ('everything at map 1/8', L(map_scale=8)),
    ('separable + 16-bit at map 1/8', L(dist='sep', f16=True, map_scale=8)),
    ('draft at map 1/2', L(map_scale=2)),
    ('separable + 16-bit at map 1/2', L(dist='sep', f16=True, map_scale=2)),
    ('draft at map 1/1', L(map_scale=1)),
    ('separable + 16-bit at map 1/1', L(dist='sep', f16=True, map_scale=1)),
]


def run(job):
    name, o, engine = job
    r = ev.evaluate(o, engine)
    r['name'] = name
    return r


def main():
    out_dir = sys.argv[1] if len(sys.argv) > 1 else HERE
    jobs = [(n, o, e) for n, o in VARIANTS for e in ev.ENGINES]
    with multiprocessing.Pool(min(4, os.cpu_count() or 1)) as pool:
        res = pool.map(run, jobs)
    for r in res:
        r['options'] = {k: (list(v) if isinstance(v, tuple) else v) for k, v in r['options'].items()}
    with open(os.path.join(out_dir, 'results.json'), 'w') as fh:
        json.dump(res, fh, indent=1)
    for r in res:
        print(r['engine'], r['name'], '|', ev.short(r))


if __name__ == '__main__':
    main()
