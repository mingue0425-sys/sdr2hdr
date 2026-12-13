#!/usr/bin/env python3
"""Paper cost of the highlight-recovery map passes at 4K, draft vs lite plans.

Same counting rule as docs/perf-budget/estimate.py (branch perf-budget,
dffafc8): each texture is read once per pass (neighbour reads hit the cache),
written once; a pass whose reads miss the cache gets a low..high range. The
draft rows reproduce that script's "Highlight recovery as coded" section
(386-1119 MB, 66 dispatches, 97.5 MB per lease), so the plans below compare
on the same footing. Not a measurement.

    python3 -I cost.py [--width 3840 --height 2160] [--json out.json]
"""
import argparse
import json
import math

MB = 1e6


def geometry(W, H, scale=None):
    scale = scale or max(1, W // 960)
    mw, mh = W // scale, H // scale
    levels = [(mw, mh)]
    while max(levels[-1]) > 1:
        lw, lh = levels[-1]
        levels.append(((lw + 1) // 2, (lh + 1) // 2))
    return dict(N=W * H, scale=scale, mw=mw, mh=mh, M=mw * mh,
                sizes=[x * y for x, y in levels], top=len(levels) - 1,
                jf_steps=int(math.ceil(math.log2(max(mw, mh)))) + 1)


def draft(g, nv12=True):
    """highlight-recovery-metal aa4a996 as coded (estimate.py rows)."""
    N, M, sizes, top = g['N'], g['M'], g['sizes'], g['top']
    pyr = sum(sizes)
    src = 1.5 * N if nv12 else 3 * N
    rows = [
        ('coverage', src + 20 * M, src + 20 * M, 1),
        ('prepare', 52 * M, 52 * M, 1),
        (f'jump flood rgba32Sint x{g["jf_steps"]}', g['jf_steps'] * 32 * M, g['jf_steps'] * 160 * M, g['jf_steps']),
        ('distance', 32 * M, 32 * M, 1),
        ('max pyramid r32F', 4 * pyr, 8 * pyr, top),
        ('ring/glow', 44 * M, 44 * M, 1),
        ('push x2 (rgba32F)', 2 * 16 * (pyr + (pyr - M)), 2 * 16 * (pyr + (pyr - M)), 2 * top),
        ('pull x2 (rgba32F)', 2 * 16 * 2 * pyr, 2 * 16 * 2 * pyr, 2 * top),
        ('final map', 61 * M, 61 * M, 1),
        ('main kernel samples map', 16 * M, 16 * M, 0),
    ]
    lease = (16 + 4 + 32 + 8 + 32 + 32 + 16) * M + (4 + 16 + 16) * pyr
    return rows, dict(shared=0.0, per_lease=lease, leases=3)


def lite(g, *, half=True, dist='sep', fuse=True, geom_top=None, colour_level=0,
         active=1.0, nv12=True, jf_steps=None):
    """A lite plan. half: 16-bit textures (rgba16F, rg16F, r16F, r8 masks).
    dist: 'sep' (two separable passes) or 'jfa_cap' (jf_steps steps).
    fuse: prepare in coverage, ring/glow in the column pass, colour+slope+max
    pyramids built together (5 levels per dispatch from 32x32 threadgroups,
    small top levels in one threadgroup), small pull levels in one dispatch,
    the level-0 pull in the final map pass. active: share of map tiles
    computed (region skip); coverage always runs on the whole frame."""
    N, M, sizes, top = g['N'], g['M'], g['sizes'], g['top']
    gt = top if geom_top is None else min(top, geom_top)
    b4, b2, b1 = (8, 4, 2) if half else (16, 8, 4)      # rgba, rg, r
    mask = 1 if half else 4
    src = 1.5 * N if nv12 else 3 * N
    a = active
    rows = []
    # coverage (+prepare): source in; cellsA rgba, inside mask, colour0 rgba
    if fuse:
        rows.append(('coverage + prepare', src + a * (b4 + mask + b4) * M, src + a * (b4 + mask + b4) * M, 1))
    else:
        rows.append(('coverage', src + a * (b4 + mask) * M, src + a * (b4 + mask) * M, 1))
        rows.append(('prepare', a * (b4 + mask + b4) * M, a * (b4 + mask + b4) * M, 1))
    if dist == 'sep':
        rows.append(('distance rows (mask in, rg8 out)', a * (mask + 2) * M, a * (mask + 2) * M, 1))
        if fuse:
            rows.append(('distance columns + ring/glow', a * (2 + b4 + mask + b2 + b4 + b1) * M,
                         a * (2 + b4 + mask + b2 + b4 + b1) * M, 1))
        else:
            rows.append(('distance columns', a * (2 + b2 + b1) * M, a * (2 + b2 + b1) * M, 1))
            rows.append(('ring/glow', a * (b4 + mask + b2 + b4) * M, a * (b4 + mask + b2 + b4) * M, 1))
    else:
        steps = jf_steps
        seed = 8 if half else 16
        rows.append(('prepare seeds', a * (mask + seed) * M, a * (mask + seed) * M, 1))
        rows.append((f'jump flood x{steps}', a * steps * 2 * seed * M, a * steps * 10 * seed * M, steps))
        rows.append(('distance + ring/glow', a * (seed + mask + b4 + b2 + b4 + b1) * M,
                     a * (seed + mask + b4 + b2 + b4 + b1) * M, 1))
    # pyramids
    up_c = sum(sizes[1:top + 1])
    up_g = sum(sizes[1:gt + 1])
    push_bytes = (b4 + b4 + b1) * M * a + b4 * up_c + (b4 + b1) * up_g     # read level 0 once, write levels
    if fuse:
        big = [L for L in range(1, top + 1) if sizes[L] > 1024]
        n_push = math.ceil(len(big) / 5) + (1 if len(big) < top else 0)
        rows.append(('build colour+slope+max pyramids', push_bytes, push_bytes, n_push))
    else:
        rows.append(('push colour', 2 * b4 * up_c + b4 * M * a, 2 * b4 * up_c + b4 * M * a, top))
        rows.append(('push slope', 2 * b4 * up_g + b4 * M * a, 2 * b4 * up_g + b4 * M * a, gt))
        rows.append(('max pyramid', 2 * b1 * up_g + b1 * M * a, 2 * b1 * up_g + b1 * M * a, gt))
    # pull: level L reads own L and pulled L+1, writes pulled L
    first = 1 if fuse else 0
    pull_c = sum(2 * b4 * sizes[L] + b4 * sizes[L + 1] for L in range(max(first, colour_level), top))
    pull_g = sum(2 * b4 * sizes[L] + b4 * sizes[L + 1] for L in range(first, gt))
    pull_c *= 1 if False else 1
    if fuse:
        small = [L for L in range(first, top) if sizes[L] <= 2048]
        n_pull = len([L for L in range(first, top) if sizes[L] > 2048]) + (1 if small else 0)
    else:
        n_pull = (top - colour_level) + gt
    # level 0/1 traffic scales with the active share
    rows.append(('pull colour+slope', a * pull_c + a * pull_g, a * pull_c + a * pull_g, n_pull))
    # final map: colour (own0 + pulled1, or pulled level), slope (own0 + pulled1), distances, max levels, map out
    fm = (b4 + b4 + b4 + b4 + b2 + 2 * b1 + b4) * M if fuse else (b4 + b4 + b2 + 2 * b1 + b4) * M
    rows.append(('final map', a * fm, a * fm, 1))
    rows.append(('main kernel samples map', b4 * M, b4 * M, 0))
    # memory: one shared scratch set, map per lease
    lev = sum(sizes[1:top + 1])
    scratch = (b4 + mask + b4 + 2 + b2 + b4 + b1) * M + b4 * lev + (b4 + b1) * sum(sizes[1:gt + 1]) \
        + 2 * b4 * sizes[1] * 2
    return rows, dict(shared=scratch, per_lease=b4 * M, leases=3)


def total(rows):
    lo = sum(r[1] for r in rows)
    hi = sum(r[2] for r in rows)
    return lo, hi, sum(r[3] for r in rows)


def summary(name, rows, mem, fps=60, gbps=65):
    lo, hi, d = total(rows)
    m = mem['shared'] + mem['per_lease'] * mem['leases']
    return dict(plan=name, mbLow=lo / MB, mbHigh=hi / MB, dispatches=d, gbpsLow=lo * fps / 1e9,
                gbpsHigh=hi * fps / 1e9, msLow=lo / (gbps * 1e9) * 1e3, msHigh=hi / (gbps * 1e9) * 1e3,
                memoryMB=m / MB, rows=[(r[0], r[1] / MB, r[2] / MB, r[3]) for r in rows])


def plans(g, active=0.25):
    cap = math.ceil(0.13 * g['mh'])
    jf = int(math.ceil(math.log2(cap))) + 1
    out = []
    out.append(summary('draft (aa4a996)', *draft(g)))
    out.append(summary('A: draft + one shared scratch set', draft(g)[0],
                       dict(shared=draft(g)[1]['per_lease'] - 16 * g['M'], per_lease=16 * g['M'], leases=3)))
    out.append(summary('B: capped jump flood, 32-bit, no fusion',
                       *lite(g, half=False, dist='jfa_cap', fuse=False, jf_steps=jf)))
    out.append(summary('C: separable distance, 32-bit, no fusion',
                       *lite(g, half=False, dist='sep', fuse=False)))
    out.append(summary('D: C + 16-bit textures', *lite(g, half=True, dist='sep', fuse=False)))
    out.append(summary('E: D + fused passes', *lite(g, half=True, dist='sep', fuse=True)))
    out.append(summary(f'F: E + region skip ({int(active * 100)}% of tiles)',
                       *lite(g, half=True, dist='sep', fuse=True, active=active)))
    out.append(summary('G: E on a frame with nothing clipped (coverage only)',
                       [('coverage (counts clipped cells; later dispatches get 0 groups)',
                         1.5 * g['N'] + 17 * g['M'], 1.5 * g['N'] + 17 * g['M'], 1)],
                       dict(shared=0, per_lease=0, leases=0)))
    return out


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--width', type=int, default=3840)
    p.add_argument('--height', type=int, default=2160)
    p.add_argument('--active', type=float, default=0.25)
    p.add_argument('--json')
    a = p.parse_args()
    g = geometry(a.width, a.height)
    res = plans(g, a.active)
    print(f"frame {a.width}x{a.height}, map {g['mw']}x{g['mh']} (1/{g['scale']}), {g['top'] + 1} levels")
    for r in res:
        print(f"\n## {r['plan']}")
        for name, lo, hi, d in r['rows']:
            span = f'{lo:7.1f}' if abs(hi - lo) < 1e-9 else f'{lo:7.1f}-{hi:.1f}'
            print(f'  {name:<50} {span:>16} MB  x{d}')
        print(f"  total {r['mbLow']:.0f}-{r['mbHigh']:.0f} MB/frame, {r['dispatches']} dispatches, "
              f"{r['gbpsLow']:.1f}-{r['gbpsHigh']:.1f} GB/s at 60 fps, {r['msLow']:.2f}-{r['msHigh']:.2f} ms at 65 GB/s, "
              f"memory {r['memoryMB']:.1f} MB")
    if a.json:
        with open(a.json, 'w') as fh:
            json.dump(res, fh, indent=1)


if __name__ == '__main__':
    main()
