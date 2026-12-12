"""Runs tools/deblock-reference/motion.py (MotionDeblock, variant 64) on test sequences and writes, per scene, the
input frames and every frame's output, running average and decisions, for HDRSample --temporal-probe to match.

Usage: python3 -I scripts/deblock_temporal_parity.py REF_DIR OUT_DIR [SUNSET_SOURCE]
Environment: SCENES=a,b to run only those scenes; VARIANT=128 for the 128 cap (default 64; HDRSample --level 128).
"""
import json, os, subprocess, sys
import numpy as np

ref_dir, out_dir = sys.argv[1], sys.argv[2]
sunset = sys.argv[3] if len(sys.argv) > 3 else None
sys.path.insert(0, ref_dir)
import motion, synthetic  # noqa: E402

log = {}
_global, _tile = motion.global_motion_px, motion.tile_motion
def global_logged(frame, average, max_shift=64, min_gain=0.2):
    v = _global(frame, average, max_shift, min_gain); log['global'] = [int(v[0]), int(v[1])]; return v
def tile_logged(frame, average, tile=64, reach=8, min_gain=0.2):
    vy, vx = _tile(frame, average, tile, reach, min_gain)
    log['tiles'] = [[int(vy[y, x]), int(vx[y, x])] for y in range(0, frame.shape[0], tile) for x in range(0, frame.shape[1], tile)]
    return vy, vx
motion.global_motion_px, motion.tile_motion = global_logged, tile_logged

def sky_frames(path, n=24, crop=(1408, 288, 1024, 576), start=2.0):
    x, y, w, h = crop
    raw = subprocess.run(['ffmpeg', '-v', 'error', '-ss', str(start), '-i', path, '-frames:v', str(n), '-vf', f'crop={w}:{h}:{x}:{y}',
                          '-pix_fmt', 'gray', '-f', 'rawvideo', '-'], capture_output=True, check=True).stdout
    return list(np.frombuffer(raw, np.uint8).reshape(n, h, w).astype(np.float64))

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
items = [(k, v) for k, v in scenes.items() if not only or k in only.split(',')]
if sunset and (not only or 'sky-sunset' in only.split(',')):
    items.append(('sky-sunset', None))
for name, scene in items:
    frames = sky_frames(sunset) if scene is None else synthetic.make_sequence(frames=16, **scene)[0]
    d = os.path.join(out_dir, name); os.makedirs(d, exist_ok=True)
    t = motion.MotionDeblock(variant=os.environ.get('VARIANT', '64'))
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
    json.dump(dict(width=int(frames[0].shape[1]), height=int(frames[0].shape[0]), frames=len(frames), decisions=decisions),
              open(os.path.join(d, 'ref.json'), 'w'), indent=1)
    summary[name] = [x['path'][0] + ('C' if x['cut'] else '') for x in decisions]
    print(name, ' '.join(summary[name]), flush=True)
