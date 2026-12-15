"""Runs tools/deblock-reference/motion.py (MotionDeblock, variant 64) on test sequences and writes, per scene, the
input frames and every frame's output, running average and decisions, for HDRSample --temporal-probe to match.

Usage: python3 -I scripts/deblock_temporal_parity.py REF_DIR OUT_DIR [SUNSET_SOURCE]
Environment: SCENES=a,b to run only those scenes; VARIANT=128 for the 128 cap (default 64; HDRSample --level 128);
MODE=both for the offline bidirectional deblock (bidir.py 'both' over the whole sequence; HDRSample --temporal-probe
... --future), where ref- and refavg- are the output and the mixed average, path the output's, and cut, globalShift,
tiles, movedShare and resetShare the forward pass's (Metal records the same). Default MODE=past (motion.py).
odd-pan3-grain (1003 x 565: partial cells, tiles and levels at the right and bottom edges) and ramp-steps-l128 (the one
input found where level 128 changes the output; always run with the 128 cap) are made here, not by synthetic.py.
ref.json records the cap as "level"; HDRSample --temporal-probe uses it when --level is not given.
"""
import json, os, subprocess, sys
import numpy as np

ref_dir, out_dir = sys.argv[1], sys.argv[2]
sunset = sys.argv[3] if len(sys.argv) > 3 else None
sys.path.insert(0, ref_dir)
import motion, synthetic  # noqa: E402
mode = os.environ.get('MODE', 'past')
assert mode in ('past', 'both'), 'MODE is past or both'
if mode == 'both':
    import bidir  # noqa: E402

log = {}
_global, _tile = motion.global_motion_px, motion.tile_motion
def global_logged(frame, average, max_shift=64, min_gain=0.2):
    v = _global(frame, average, max_shift, min_gain); log['global'] = [int(v[0]), int(v[1])]; return v
def tile_logged(frame, average, tile=64, reach=8, min_gain=0.2):
    vy, vx = _tile(frame, average, tile, reach, min_gain)
    log['tiles'] = [[int(vy[y, x]), int(vx[y, x])] for y in range(0, frame.shape[0], tile) for x in range(0, frame.shape[1], tile)]
    return vy, vx
motion.global_motion_px, motion.tile_motion = global_logged, tile_logged

def odd_frames(h=565, w=1003, n=12):
    """1003 x 565, 12 frames: smooth shading with 1-code steps every 200 px, panning 3 px a frame, grain 0.6."""
    rng = np.random.default_rng(7)
    yy, xx = np.mgrid[0:h + 64, 0:w + 64]
    base = 100 + 40 * np.sin(xx / 37.0) * np.cos(yy / 53.0) + np.floor(xx / 200.0)
    return [base[16 + (i % 3):16 + (i % 3) + h, 3 * i:3 * i + w] + rng.normal(0, 0.6, (h, w)) for i in range(n)]

def ramp_frames(h=720, w=1280, n=12):
    """1280 x 720, 12 frames: 1-code steps every 320 px across and 240 px down, drifting 2 px a frame, no grain."""
    yy, xx = np.mgrid[0:h, 0:w]
    return [90 + np.floor((xx + 2 * i) / 320.0) + np.floor(yy / 240.0) for i in range(n)]

made = {'odd-pan3-grain': (odd_frames, None), 'ramp-steps-l128': (ramp_frames, '128')}

def sky_frames(path, n=24, crop=(1408, 288, 1024, 576), start=2.0):
    x, y, w, h = crop
    raw = subprocess.run(['ffmpeg', '-v', 'error', '-ss', str(start), '-i', path, '-frames:v', str(n), '-vf', f'crop={w}:{h}:{x}:{y}',
                          '-pix_fmt', 'gray', '-f', 'rawvideo', '-'], capture_output=True, check=True).stdout
    return list(np.frombuffer(raw, np.uint8).reshape(n, h, w).astype(np.float64))

def run_both(frames, variant, d):
    """bidir.BidirectionalDeblock('both').run step by step, so that each frame's forward decisions and output path
    can be logged. Writes in-, ref- (output) and refavg- (mixed average); returns the decisions."""
    frames = [np.rint(np.clip(f, 0, 255)) for f in frames]
    for i, f in enumerate(frames):
        f.astype(np.uint8).tofile(os.path.join(d, f'in-{i:03d}.u8'))
    kw = dict(variant=variant)
    fwd = bidir._Recorder(**kw)
    f_states, forward = [], []
    for f in frames:
        log.clear()
        cuts = len(fwd.cuts)
        f_states.append(fwd.step(f))
        forward.append(dict(cut=len(fwd.cuts) > cuts, globalShift=log.get('global'), tiles=log.get('tiles'),
                            movedShare=fwd.moved_share[-1], resetShare=fwd.reset_share[-1]))
    bwd = bidir._Recorder(**kw)
    b_states = [None] * len(frames)
    for t in range(len(frames) - 1, -1, -1):
        b_states[t] = bwd.step(frames[t])
    out_filter = motion.MotionDeblock(**kw)
    out_filter._candidates = [None]
    decisions = []
    for i, (y, fs, bs) in enumerate(zip(frames, f_states, b_states)):
        s = bidir.combine(fs, bs, fwd.alpha)
        for k in bidir.STATE:
            setattr(out_filter, k, s[k])
        pick = None if s['restarted'] else np.zeros(y.shape, dtype=np.int8)
        if s['restarted']:
            out_filter.held = None
        singles = out_filter.single_frames
        out = out_filter._output(y, pick)
        out.astype(np.float32).tofile(os.path.join(d, f'ref-{i:03d}.f32'))
        s['average'].astype(np.float32).tofile(os.path.join(d, f'refavg-{i:03d}.f32'))
        decisions.append(dict(frame=i, path='clean' if out_filter.single_frames > singles else 'grain',
                              noiseMedian=float(np.median(s['noise'])), noiseCountMax=float(s['noise_count'].max()),
                              **forward[i]))
    return decisions

scenes = {
    'still-clean': dict(),
    'still-grain': dict(grain_std=0.2),
    'intra-pan3-grain': dict(pan=3, grain_std=0.2),
    'inter-pan3-grain': dict(pan=3, grain_std=0.2, codec='inter'),
    'inter-zoom-grain': dict(zoom=1.01, grain_std=0.2, codec='inter'),
    'cut10-grain': dict(grain_std=0.2, cut_at=10),
}
only = os.environ.get('SCENES')
summary = {}
items = [(k, v) for k, v in list(scenes.items()) + list(made.items()) if not only or k in only.split(',')]
if sunset and (not only or 'sky-sunset' in only.split(',')):
    items.append(('sky-sunset', None))
for name, scene in items:
    variant = os.environ.get('VARIANT', '64')
    if scene is None: frames = sky_frames(sunset)
    elif isinstance(scene, tuple): frames = scene[0](); variant = scene[1] or variant
    else: frames = synthetic.make_sequence(frames=16, **scene)[0]
    d = os.path.join(out_dir, name); os.makedirs(d, exist_ok=True)
    if mode == 'both':
        decisions = run_both(frames, variant, d)
        json.dump(dict(width=int(frames[0].shape[1]), height=int(frames[0].shape[0]), frames=len(frames), level=int(variant),
                       mode=mode, decisions=decisions),
                  open(os.path.join(d, 'ref.json'), 'w'), indent=1)
        summary[name] = [x['path'][0] + ('C' if x['cut'] else '') for x in decisions]
        print(name, ' '.join(summary[name]), flush=True)
        continue
    t = motion.MotionDeblock(variant=variant)
    decisions = []
    for i, f in enumerate(frames):
        f = np.rint(np.clip(f, 0, 255))
        f.astype(np.uint8).tofile(os.path.join(d, f'in-{i:03d}.u8'))
        log.clear()
        singles, cuts = t.single_frames, len(t.cuts)
        out = t(f)
        out.astype(np.float32).tofile(os.path.join(d, f'ref-{i:03d}.f32'))
        t.average.astype(np.float32).tofile(os.path.join(d, f'refavg-{i:03d}.f32'))
        decisions.append(dict(frame=i, path='clean' if t.single_frames > singles else 'grain', cut=len(t.cuts) > cuts,
                              globalShift=log.get('global'), tiles=log.get('tiles'), movedShare=t.moved_share[-1],
                              resetShare=t.reset_share[-1], noiseMedian=float(np.median(t.noise)),
                              noiseCountMax=float(t.noise_count.max())))
    json.dump(dict(width=int(frames[0].shape[1]), height=int(frames[0].shape[0]), frames=len(frames), level=int(variant),
                   decisions=decisions),
              open(os.path.join(d, 'ref.json'), 'w'), indent=1)
    summary[name] = [x['path'][0] + ('C' if x['cut'] else '') for x in decisions]
    print(name, ' '.join(summary[name]), flush=True)
