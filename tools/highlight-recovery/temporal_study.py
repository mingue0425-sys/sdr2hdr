"""Frame-to-frame study of highlight recovery: flicker and accuracy on the
sequences in temporal_synth.py, per-frame recovery against the current
engine (off) and against recovery with statistics carried across frames.

Usage: python3 -I temporal_study.py [OUTPUT_DIR] [--jobs N] [--quick]
Writes temporal_results.json and TEMPORAL_RESULTS.md.

Error per pixel: e = log2(output luminance / target luminance), the target
being the same ideal as study.py (engine curve to the clip, then one scene
stop per output stop, soft-capped). Real motion and real brightening are in
the target, so only what the method adds shows up in e.

  accuracy   mean |e| over highlight pixels (SDR largest channel >= 0.97),
             averaged over frames (stops)
  flicker    temporal roughness of the error, following each object:
             mean over highlight pixels of frame t (grown by 2 px for the
             rim) of |e_t - (e'_{t-1} + e'_{t+1}) / 2| (stops), where e' is
             the neighbouring frame's error read at the same point of the
             object (its known motion, bilinear). An error that rides along
             with the object (a fixed shape error), a constant bias or a
             steady drift scores 0; an error that jumps up and down from
             frame to frame scores its size.
  fixed-pixel flicker   the same at fixed pixels (no motion following).
             For moving objects this also counts the object's own shape
             error sweeping past the pixel, so it overstates flicker; kept
             for reference
  flicker p99, share > 0.02   the same per pixel: 99th percentile, and the
             share of pixels whose roughness is above 0.02 stops (1.4%)
  object flicker   the same roughness for each light's mean error over its
             highlight pixels (the whole light pulsing), mean over objects
  peak flicker     the same for each light's brightest pixel against the
             target's brightest pixel
  core flicker   the motion-followed roughness over pixels clipped in all
             three channels in frame t and at the followed points of t-1 and
             t+1 (SDR smallest channel >= 0.97):
             the current engine is a flat plateau there (0), so anything is
             added by recovery
  step       mean |e_t - e_{t-1}| (includes slow drift; for reference)

  edge band flicker / accuracy   the motion-followed flicker and the
             accuracy over highlight pixels (grown 2 px) not clipped in all
             three channels: the partly clipped rim rebuilt pixel by pixel

Methods named 'offline ...' (hr_offline.OfflineRecovery) see the whole
sequence at once; see OFFLINE_RESULTS.md.

Frames whose triple (t-1, t, t+1) spans a scene cut are left out of the
flicker numbers; the 8 frames after each cut are reported on their own.
"""
import json
import os
import sys
import time
from multiprocessing import Pool

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hr_core as hr  # noqa: E402
import hr_temporal as ht  # noqa: E402
import hr_offline as ho  # noqa: E402
import temporal_synth as ts  # noqa: E402

ENGINES = {
    'edr-4x': dict(peak_nits=1000, headroom=4.0, edr=True),
    'pq-1000': dict(peak_nits=1000, headroom=4.0, edr=False),
}

# Pass/fail line, fixed before the measurement: per-frame recovery passes a
# sequence if its pixel flicker is at most 5% above off, and its object and
# peak flicker are at most 5% above off or under 0.003 stops (0.2%).
REL_LIMIT = 1.05
ABS_FLOOR = 0.003


class Stateless:
    def __init__(self, fn):
        self.fn = fn

    def step(self, s):
        return self.fn(s)


def method_factory(name, engine):
    if name == 'off':
        return Stateless(engine.base)
    if name == 'per-frame':
        return Stateless(lambda s: hr.recover(s, engine)[0])
    if name == 'hue only':
        return Stateless(lambda s: hr.recover(s, engine, use_dome=False)[0])
    if name == 'hue only 1/4':
        return Stateless(lambda s: hr.recover(s, engine, use_dome=False, map_scale=4)[0])
    if name.startswith('oracle stats'):
        f = 4 if '1/4' in name else 1
        o = Stateless(None)
        o.wants_clean = True
        o.step2 = lambda s, clean: ht.apply_stats(s, engine, ht.frame_stats(clean, map_scale=f))
        return o
    if name == 'per-frame 1/4':
        return Stateless(lambda s: hr.recover(s, engine, map_scale=4)[0])
    if name == 'per-frame, sub-pixel depth':
        return Stateless(lambda s: ht.apply_stats(s, engine, ht.frame_stats(s, subpixel_depth=True)))
    if name == 'per-frame 1/4, max pool':
        return Stateless(lambda s: ht.apply_stats(s, engine, ht.frame_stats(s, inside_pool='max', map_scale=4)))
    if name == 'per-frame 1/4, sub-pixel depth':
        return Stateless(lambda s: ht.apply_stats(s, engine, ht.frame_stats(s, subpixel_depth=True, map_scale=4)))
    if name.startswith('offline'):
        # offline (whole clip known): shot-bounded, both directions
        kw = {}
        rest = name[len('offline'):].strip()
        if rest.startswith('1/4'):
            kw['map_scale'] = 4
            rest = rest[3:].strip()
        for part in [p.strip() for p in rest.strip(', ').split(',') if p.strip()]:
            if part == 'maps only':
                kw['window'] = 0
            elif part == 'gain only':
                kw.update(smooth_maps=False, dome_window=0)
            elif part.startswith('window '):
                kw['window'] = int(part.split()[1])
            elif part.startswith('sigma '):
                kw['sigma'] = float(part.split()[1])
            elif part.startswith('band '):
                kw['gain_band'] = float(part.split()[1])
            elif part == 'no reset':
                kw.update(cut_stops=1e9, cut_clip_share=1e9)
            else:
                raise ValueError(part)
        return ho.OfflineRecovery(engine, **kw)
    if name.startswith('temporal'):
        kw = {}
        rest = name[len('temporal'):].strip()
        if rest.startswith('1/4'):
            kw['map_scale'] = 4
            rest = rest[3:].strip()
        for part in [p.strip() for p in rest.strip(', ').split(',') if p.strip()]:
            if part.startswith('no '):
                key = part[3:]
                kw[{'depth': 'subpixel_depth'}.get(key, 'carry_' + key)] = False
            elif part.startswith('alpha '):
                kw['alpha'] = float(part.split()[1])
            elif part == 'sub-pixel depth':
                kw['subpixel_depth'] = True
            elif part == 'mean pool':
                kw['inside_pool'] = 'mean'
            elif part == 'max pool':
                kw['inside_pool'] = 'max'
            elif part == 'only depth':
                kw.update(carry_k=False, carry_glow=False, carry_q=False, carry_dome=False)
            elif part == 'no reset':
                kw.update(cut_stops=1e9, cut_clip_share=1e9)
            else:
                raise ValueError(part)
        return ht.TemporalRecovery(engine, **kw)
    raise ValueError(name)


def dilate(mask, r):
    m = mask.copy()
    for _ in range(r):
        p = np.pad(m, 1)
        m = p[1:-1, 1:-1] | p[:-2, 1:-1] | p[2:, 1:-1] | p[1:-1, :-2] | p[1:-1, 2:]
    return m


def run_job(args):
    seq, ename, mname = args
    eng = hr.Engine(**ENGINES[ename])
    m = method_factory(mname, eng)
    make, n, noise, seed, cuts = ts.SEQUENCES[seq]
    E, NEAR, CORE, OBJ, PEAK, IDS, NAMES = [], [], [], [], [], [], []
    t0 = time.time()
    seq_frames = list(ts.frames(seq))
    outs = m.run([f[3] for f in seq_frames]) if hasattr(m, 'run') else None
    for fi, (truth, ids, objects, sdr) in enumerate(seq_frames):
        if outs is not None:
            out = outs[fi]
        elif getattr(m, 'wants_clean', False):
            out = m.step2(sdr, ts.synth.to_sdr(truth, noise_codes=0.0))
        else:
            out = m.step(sdr)
        tgt = eng.target(truth)
        Lo, Lt = hr.luma(out), hr.luma(tgt)
        e = np.log2(np.maximum(Lo, 1e-6) / np.maximum(Lt, 1e-6)).astype(np.float32)
        near = sdr.max(axis=2) >= 0.97
        E.append(e)
        NEAR.append(near)
        CORE.append(sdr.min(axis=2) >= 0.97)
        IDS.append(ids)
        NAMES.append([nm for nm, _ in objects])
        objs, peaks = {}, {}
        for i, (name, cls) in enumerate(objects):
            if cls == 'background':
                continue
            reg = (ids == i) & near
            if reg.sum() >= 20:
                objs[name] = float(e[reg].mean())
                peaks[name] = float(np.log2(Lo[reg].max() / Lt[reg].max()))
        OBJ.append(objs)
        PEAK.append(peaks)
    secs = time.time() - t0
    E = np.stack(E)
    NEAR = np.stack(NEAR)
    CORE = np.stack(CORE)

    def spans_cut(t):
        return any(t - 1 < c <= t + 1 for c in cuts)

    after = set()
    for c in cuts:
        after.update(range(c, min(c + 8, n)))

    acc = [float(np.abs(E[t][NEAR[t]]).mean()) for t in range(n) if NEAR[t].any()]
    rough_all, core_all, steps, obj_r, peak_r = [], [], [], [], []
    mc_all, mc_core, mc_band = [], [], []
    yy, xx = np.mgrid[0:E.shape[1], 0:E.shape[2]].astype(float)
    for t in range(1, n - 1):
        if spans_cut(t):
            continue
        mask = dilate(NEAR[t - 1] | NEAR[t] | NEAR[t + 1], 2)
        if not mask.any():
            continue
        r = np.abs(E[t] - 0.5 * (E[t - 1] + E[t + 1]))[mask]
        rough_all.append(r)
        core = CORE[t - 1] & CORE[t] & CORE[t + 1]
        if core.any():
            core_all.append(np.abs(E[t] - 0.5 * (E[t - 1] + E[t + 1]))[core])
        # motion-compensated: follow each object's own motion into t-1 and t+1
        cp, c0, cn = ts.centres(seq, t - 1), ts.centres(seq, t), ts.centres(seq, t + 1)
        bdy, bdx, fdy, fdx = (np.zeros_like(yy) for _ in range(4))
        for i, nm in enumerate(NAMES[t]):
            if nm in c0:
                sel = IDS[t] == i
                bdy[sel], bdx[sel] = c0[nm][0] - cp[nm][0], c0[nm][1] - cp[nm][1]
                fdy[sel], fdx[sel] = cn[nm][0] - c0[nm][0], cn[nm][1] - c0[nm][1]
        ep = ht.bilinear_at(E[t - 1], yy - bdy, xx - bdx)
        en = ht.bilinear_at(E[t + 1], yy + fdy, xx + fdx)
        rmc = np.abs(E[t] - 0.5 * (ep + en))
        mmask = dilate(NEAR[t], 2)
        mc_all.append(rmc[mmask])
        # edge band: highlight pixels (grown 2 px) that are not clipped in
        # all three channels: the partly clipped rim, rebuilt per pixel
        mc_band.append(rmc[mmask & ~CORE[t]])
        cpw = ht.bilinear_at(CORE[t - 1].astype(float), yy - bdy, xx - bdx)
        cnw = ht.bilinear_at(CORE[t + 1].astype(float), yy + fdy, xx + fdx)
        mcore = CORE[t] & (cpw > 0.99) & (cnw > 0.99)
        if mcore.any():
            mc_core.append(rmc[mcore])
        steps.append(float(np.abs(E[t] - E[t - 1])[mask].mean()))
        for name in OBJ[t]:
            if name in OBJ[t - 1] and name in OBJ[t + 1]:
                obj_r.append(abs(OBJ[t][name] - 0.5 * (OBJ[t - 1][name] + OBJ[t + 1][name])))
                peak_r.append(abs(PEAK[t][name] - 0.5 * (PEAK[t - 1][name] + PEAK[t + 1][name])))
    R = np.concatenate(rough_all)
    M = np.concatenate(mc_all)
    res = dict(sequence=seq, engine=ename, method=mname, seconds=round(secs, 1),
               accuracy=float(np.mean(acc)),
               flicker=float(M.mean()), flicker_p99=float(np.percentile(M, 99)),
               share_over_002=float((M > 0.02).mean()),
               fixed_pixel_flicker=float(R.mean()),
               object_flicker=float(np.mean(obj_r)) if obj_r else 0.0,
               peak_flicker=float(np.mean(peak_r)) if peak_r else 0.0,
               step=float(np.mean(steps)))
    B = np.concatenate(mc_band)
    res.update(band_flicker=float(B.mean()), band_flicker_p99=float(np.percentile(B, 99)))
    band_acc = [float(np.abs(E[t][NEAR[t] & ~CORE[t]]).mean()) for t in range(n) if (NEAR[t] & ~CORE[t]).any()]
    res['band_accuracy'] = float(np.mean(band_acc))
    if mc_core:
        C = np.concatenate(mc_core)
        res.update(core_flicker=float(C.mean()), core_flicker_p99=float(np.percentile(C, 99)),
                   core_share_over_002=float((C > 0.02).mean()))
    if core_all:
        res['fixed_pixel_core_flicker'] = float(np.concatenate(core_all).mean())
    if cuts:
        res['accuracy_after_cut'] = float(np.mean([np.abs(E[t][NEAR[t]]).mean() for t in sorted(after) if NEAR[t].any()]))
        res['accuracy_before_cut'] = float(np.mean([np.abs(E[t][NEAR[t]]).mean() for t in range(n) if t not in after and NEAR[t].any()]))
        # roughness inside the 8 frames after each cut (triples after the cut only)
        rr = []
        for t in sorted(after):
            if t - 1 >= 0 and t + 1 < n and not spans_cut(t):
                mask = dilate(NEAR[t - 1] | NEAR[t] | NEAR[t + 1], 2)
                if mask.any():
                    rr.append(np.abs(E[t] - 0.5 * (E[t - 1] + E[t + 1]))[mask])
        res['flicker_after_cut'] = float(np.concatenate(rr).mean()) if rr else 0.0
        if hasattr(m, 'cuts'):
            res['cuts_detected'] = list(m.cuts)
    if hasattr(m, 'cuts') and not cuts:
        res['cuts_detected'] = list(m.cuts)
    return res


MAIN_METHODS = ['off', 'hue only', 'per-frame', 'per-frame 1/4', 'per-frame 1/4, max pool',
                'temporal', 'temporal alpha 0.125', 'temporal 1/4']


def run(jobs, n_proc):
    with Pool(n_proc) as p:
        return p.map(run_job, jobs, chunksize=1)


def main():
    args = [a for a in sys.argv[1:]]
    out_dir = os.path.dirname(os.path.abspath(__file__))
    n_proc = os.cpu_count() or 1
    methods = MAIN_METHODS
    seqs = list(ts.SEQUENCES)
    engines = list(ENGINES)
    i = 0
    while i < len(args):
        a = args[i]
        if a == '--jobs':
            n_proc = int(args[i + 1]); i += 2; continue
        if a == '--methods':
            methods = args[i + 1].split(';'); i += 2; continue
        if a == '--sequences':
            seqs = args[i + 1].split(','); i += 2; continue
        if a == '--engines':
            engines = args[i + 1].split(','); i += 2; continue
        if a == '--json':
            json_name = args[i + 1]; i += 2; continue
        out_dir = a; i += 1
    json_name = locals().get('json_name', 'temporal_results.json')
    jobs = [(s, e, m) for e in engines for s in seqs for m in methods]
    # longest first
    jobs.sort(key=lambda j: (('1/4' in j[2]), j[2] == 'off'))
    results = run(jobs, n_proc)
    with open(os.path.join(out_dir, json_name), 'w') as fh:
        json.dump(dict(rel_limit=REL_LIMIT, abs_floor=ABS_FLOOR, results=results), fh, indent=1)
    print(json.dumps(results, indent=1))


if __name__ == '__main__':
    main()
