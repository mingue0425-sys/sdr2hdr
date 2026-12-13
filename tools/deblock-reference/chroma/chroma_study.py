"""Stage 2: the chroma deblock prototype (chroma_deblock.py) on the stage 1 scenes, on edges and thin colour, and over
time. Writes chroma_results.json. Delta E ITP throughout (1 = just noticeable), preset calibratedV5 unless noted.

A. Staircase: off / 'R2c' (single-frame, joint gate, luma guard 1.5) / 'R2c-plain' (each plane alone, no guard), on
   the four scenes, chroma DC 0.8 and 2.0, luma stored exactly (chroma alone) and luma coded then luma-deblocked
   (what the engine would show with both filters). Nearest and bilinear upsampling.
B. Edges: the same scenes with the details (red disc, 2-px cyan line, dark building with sky-like chroma, a faint
   2-code tint patch, luma+chroma texture), chroma DC 2.0, luma coded + luma-deblocked. Band = luma px within 6 px of a detail edge.
   Added edge error = p95 chroma Delta E in the band, filter minus off; tint kept = the patch's Cb/Cr offset after /
   before; line, disc, texture = mean chroma Delta E on them (a rise means the filter took colour detail away);
   texture kept = fine chroma detail (std minus a 5x5 mean) in the texture after the filter / before it.
   'R2c-range2' (range 2 codes) shows what a wider gate costs. Added step = the largest step the filter adds between
   neighbouring chroma samples, in codes (the luma rule is 0.25).
C. Time: 24 frames, still (colour drift 0.03 code/frame) and pans of 1, 3 and 8 px/frame, clean and with chroma
   grain (std 0.35 code), off / R2c / 'R4c' (temporal, joint, guard). Flicker = mean Delta E between consecutive
   output frames after undoing the pan (frames 8...23), as a change against off; error = p95 against truth.
"""
import json
import os
import sys
import time
from multiprocessing import Pool

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))

import numpy as np  # noqa: E402
import chroma_synthetic as cs  # noqa: E402
import chroma_deblock as cd  # noqa: E402
import hdr_model as hm  # noqa: E402
import measure as ms  # noqa: E402
from deblock_reference import deblock  # noqa: E402

H, W = 720, 1280
METHODS = {
    'off': None,
    'R2c': dict(temporal=False),
    'R2c-plain': dict(temporal=False, joint=False, luma_guard=None),
    'R2c-range2': dict(temporal=False, range_codes=2.0),
    'R4c': dict(temporal=True),
}


def luma_deblock(y):
    return deblock(y, variant='128', range_codes=1.0, clamp_codes=1.0, strength=1.0, gate='gradient')


def border_mask(margin=4):
    m = np.ones((H, W), bool)
    m[:margin] = m[-margin:] = False
    m[:, :margin] = m[:, -margin:] = False
    return m


def dilate(m, r):
    out = m.copy()
    for dy in range(-r, r + 1):
        for dx in range(-r, r + 1):
            out |= np.roll(np.roll(m, dy, 0), dx, 1)
    return out


def run_method(method, cb, cr, y):
    if METHODS[method] is None:
        return cb, cr
    return cd.ChromaDeblock(**METHODS[method])(cb, cr, y)


def part_a(scene):
    rows = []
    ty, tcb, tcr = cs.make_frame(scene, H, W, chroma_dc=None, luma='exact')['truth']
    mask = border_mask()
    for preset in ('v5', 'v5-impact'):
        ref = ms.output(ty, tcb, tcr, preset)
        for dc in (0.8, 2.0):
            for luma in ('exact', 'deblocked'):
                f = cs.make_frame(scene, H, W, chroma_dc=dc, luma='exact' if luma == 'exact' else 'coded')
                y = f['y'] if luma == 'exact' else luma_deblock(f['y'])
                for method in ('off', 'R2c', 'R2c-plain', 'R2c-range2'):
                    if preset != 'v5' and method in ('R2c-plain', 'R2c-range2'):
                        continue
                    cb, cr = run_method(method, f['cb'], f['cr'], y)
                    added = max(ms.added_step(f['cb'], cb), ms.added_step(f['cr'], cr))
                    for up in ('nearest', 'bilinear'):
                        out = ms.output(y, cs.upsample(cb, H, W, up), cs.upsample(cr, H, W, up), preset)
                        r = ms.report(out, ref, mask)
                        r.update(part='A', scene=scene, preset=preset, chroma_dc=dc, luma=luma, method=method,
                                 upsample=up, added_step_codes=added)
                        rows.append(r)
    return rows


def part_b(scene):
    rows = []
    f0 = cs.make_frame(scene, H, W, chroma_dc=None, luma='exact', detail=True)
    ty, tcb, tcr = f0['truth']
    ref = ms.output(ty, tcb, tcr, 'v5')
    details = f0['disc'] | f0['line'] | f0['building'] | f0['tint'] | f0['texture']
    edge = details ^ np.roll(details, 1, 0) | details ^ np.roll(details, 1, 1)
    band = dilate(edge, 6) & border_mask()
    flat = ~dilate(details, 24) & border_mask()
    tint, building = f0['tint'], f0['building']
    ring = dilate(tint, 12) & ~dilate(tint, 4)
    f = cs.make_frame(scene, H, W, chroma_dc=2.0, luma='coded', detail=True)
    y = luma_deblock(f['y'])
    texture = f0['texture'] & ~dilate(~f0['texture'], 8)
    ctex = texture[1::2, ::2]  # chroma samples (left siting: row 2j+1, column 2i)
    cflat = flat[1::2, ::2]
    for method in ('off', 'R2c', 'R2c-plain', 'R2c-range2'):
        cb, cr = run_method(method, f['cb'], f['cr'], y)
        added = max(ms.added_step(f['cb'], cb, cflat), ms.added_step(f['cr'], cr, cflat))
        tex_kept = (ms.detail_energy(cb, ctex) + ms.detail_energy(cr, ctex)) / (
            ms.detail_energy(f['cb'], ctex) + ms.detail_energy(f['cr'], ctex))
        for up in ('nearest', 'bilinear'):
            ucb, ucr = cs.upsample(cb, H, W, up), cs.upsample(cr, H, W, up)
            out = ms.output(y, ucb, ucr, 'v5')
            dch = hm.delta_itp(out, ref, chroma_only=True)
            t_off = (tcb[tint].mean() - tcb[ring].mean(), tcr[tint].mean() - tcr[ring].mean())
            inner = tint & ~dilate(~tint, 4)
            kept = ((ucb[inner].mean() - ucb[ring].mean()) / t_off[0], (ucr[inner].mean() - ucr[ring].mean()) / t_off[1])
            bedge = band & dilate(building ^ np.roll(building, 1, 1) | building ^ np.roll(building, 1, 0), 6)
            rows.append(dict(part='B', scene=scene, method=method, upsample=up,
                             band_p95=float(np.percentile(dch[band], 95)), band_max=float(dch[band].max()),
                             building_edge_p95=float(np.percentile(dch[bedge], 95)),
                             line_mean=float(dch[f0['line']].mean()), disc_mean=float(dch[f0['disc']].mean()),
                             tint_kept_cb=float(kept[0]), tint_kept_cr=float(kept[1]),
                             texture_chroma_mean=float(dch[texture].mean()), texture_detail_kept=tex_kept,
                             added_step_codes=added,
                             flat_p95=float(np.percentile(hm.delta_itp(out, ref)[flat], 95))))
    return rows


def part_c(job):
    scene, pan, grain = job
    frames = 24
    rng = np.random.default_rng(17)
    mask = border_mask(12)
    outs = {m: [] for m in ('off', 'R2c', 'R4c')}
    errs = {m: [] for m in outs}
    filters = {'R2c': cd.ChromaDeblock(**METHODS['R2c']), 'R4c': cd.ChromaDeblock(**METHODS['R4c'])}
    for t in range(frames):
        drift = 0.03 * t / 219.0
        f = cs.make_frame(scene, H, W, chroma_dc=2.0, luma='exact', drift=drift, shift=pan * t,
                          chroma_grain=grain, rng=rng)
        ty, tcb, tcr = f['truth']
        ref = ms.output(ty, tcb, tcr, 'v5')
        for m in outs:
            cb, cr = (f['cb'], f['cr']) if m == 'off' else filters[m](f['cb'], f['cr'], f['y'])
            o = ms.output(f['y'], cs.upsample(cb, H, W, 'nearest'), cs.upsample(cr, H, W, 'nearest'), 'v5')
            outs[m].append(o)
            if t >= 8:
                errs[m].append(float(np.percentile(hm.delta_itp(o, ref)[mask], 95)))
    rows = []
    flick = {}
    for m, seq in outs.items():
        d = []
        for t in range(8, frames):
            a, b = seq[t], seq[t - 1]
            s = pan
            # undo the pan: out_t(x) against out_{t-1}(x - pan)
            diff = hm.delta_itp(a[:, s:], b[:, :W - s]) if s else hm.delta_itp(a, b)
            mk = mask[:, s:] if s else mask
            d.append(float(diff[mk].mean()))
        flick[m] = float(np.mean(d))
        start = []
        for t in range(1, 8):
            a, b = seq[t], seq[t - 1]
            diff = hm.delta_itp(a[:, pan:], b[:, :W - pan]) if pan else hm.delta_itp(a, b)
            start.append(float(diff[(mask[:, pan:] if pan else mask)].mean()))
        rows.append(dict(part='C', scene=scene, pan=pan, grain=grain, method=m, flicker=flick[m],
                         start_flicker_max=max(start), err_p95=float(np.mean(errs[m]))))
    for r in rows:
        r['flicker_vs_off'] = r['flicker'] / flick['off'] - 1.0
    return rows


def main(quick=False):
    t0 = time.time()
    scenes = list(cs.SCENES)
    jobs_c = [(s, p, g) for s in ('sunset', 'glow') for p in (0, 1, 3, 8) for g in (0.0, 0.35)]
    if quick:
        scenes, jobs_c = ['glow'], [('glow', 3, 0.0)]
    with Pool(4) as pool:
        ra = pool.map(part_a, scenes)
        rb = pool.map(part_b, scenes)
        rc = pool.map(part_c, jobs_c)
    rows = [r for rs in ra + rb + rc for r in rs]
    for r in rows:
        if r['part'] == 'A':
            print(f"A {r['scene']:8s} {r['preset']:9s} dc{r['chroma_dc']} luma {r['luma']:9s} {r['method']:9s} "
                  f"{r['upsample']:8s} err95 {r['err_p95']:5.2f} >1/Mpx {r['steps_over_1_per_mpx']:7.0f} "
                  f">2/Mpx {r['steps_over_2_per_mpx']:7.0f} stepmax {r['step_max']:5.2f} added {r['added_step_codes']:.3f}")
        elif r['part'] == 'B':
            print(f"B {r['scene']:8s} {r['method']:9s} {r['upsample']:8s} band95 {r['band_p95']:5.2f} "
                  f"bandmax {r['band_max']:5.2f} bldg95 {r['building_edge_p95']:5.2f} line {r['line_mean']:5.2f} "
                  f"disc {r['disc_mean']:5.2f} tex {r['texture_chroma_mean']:5.2f} kept {r['texture_detail_kept']:4.2f} tint {r['tint_kept_cb']:4.2f}/{r['tint_kept_cr']:4.2f} "
                  f"added {r['added_step_codes']:.3f} "
                  f"flat95 {r['flat_p95']:5.2f}")
        else:
            print(f"C {r['scene']:8s} pan {r['pan']} grain {r['grain']:4.2f} {r['method']:4s} "
                  f"flicker {r['flicker']:6.3f} ({100 * r['flicker_vs_off']:+6.1f}%) start max "
                  f"{r['start_flicker_max']:6.3f} err95 {r['err_p95']:5.2f}")
    if not quick:
        with open(os.path.join(HERE, 'chroma_results.json'), 'w') as fh:
            json.dump(rows, fh, indent=1)
    print(f'{time.time() - t0:.0f} s')


if __name__ == '__main__':
    main('--quick' in sys.argv)
