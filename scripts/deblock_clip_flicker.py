"""Frame-to-frame change of the 10-bit Y' in an off | on clip from HDRSample --clip, inside the source flat mask.

Usage: python3 -I scripts/deblock_clip_flicker.py CLIP.mov SOURCE x,y,w,h [STUDY.json]   (the clip's --from must be 1 s)

With the source-study JSON of a temporal run (--on-deblock 64t), frames are also split into the 8 frames from each
scene cut or restart on (the cut frame and the 7 after it) and the rest.
"""
import json
import sys, subprocess, numpy as np
clip, src, crop = sys.argv[1], sys.argv[2], [int(v) for v in sys.argv[3].split(',')]
x, y, w, h = crop; W = 2*w + 16
pc = subprocess.Popen(['ffmpeg','-v','error','-i',clip,'-f','rawvideo','-pix_fmt','gray10le','-'], stdout=subprocess.PIPE)
ps = subprocess.Popen(['ffmpeg','-v','error','-ss','1','-i',src,'-frames:v','1200','-vf',f'crop={w}:{h}:{x}:{y}','-f','rawvideo','-pix_fmt','gray','-'], stdout=subprocess.PIPE)
after_cut = None
if len(sys.argv) > 4:
    study = json.load(open(sys.argv[4]))
    frames = next(iter(study['temporal'].values()))
    lead = len(frames) - round(study['seconds'] * study['framesPerSecond'])
    flags = [f['cut'] or f['restart'] for f in frames]
    after_cut = [any(flags[max(0, i - 7):i + 1]) for i in range(len(flags))][lead:]
prev = None; acc = {'off': [0, 0.0, 0], 'on': [0, 0.0, 0]}; n = 0
split = {(k, c): [0, 0.0, 0] for k in ('off', 'on') for c in (True, False)}
while True:
    a = pc.stdout.read(W*h*2); b = ps.stdout.read(w*h)
    if len(a) < W*h*2 or len(b) < w*h: break
    Y = np.frombuffer(a, '<u2').reshape(h, W).astype(np.int32)
    s = np.frombuffer(b, np.uint8).reshape(h, w)
    blk = s.reshape(h//32, 32, w//32, 32); flat = np.repeat(np.repeat((blk.max((1,3)).astype(int) - blk.min((1,3))) <= 1, 32, 0), 32, 1)
    halves = {'off': Y[:, :w], 'on': Y[:, w+16:]}
    if prev is not None:
        m = flat & prev[2]
        for k in halves:
            d = np.abs(halves[k] - prev[0][k])[m]
            acc[k][0] += int((d > 0).sum()); acc[k][1] += float(d.sum()); acc[k][2] += int(m.sum())
            if after_cut is not None and n < len(after_cut):
                t = split[(k, after_cut[n])]
                t[0] += int((d > 0).sum()); t[1] += float(d.sum()); t[2] += int(m.sum())
    prev = (halves, None, flat); n += 1
print(f'frames {n}')
for k in acc:
    c, s_, m = acc[k]; print(f'{k}: changed share {c/m:.4f}  mean |dY| {s_/m:.4f} (10-bit codes)')
print(f'on/off: changed share {acc["on"][0]/acc["off"][0]:.3f}, mean |dY| {acc["on"][1]/acc["off"][1]:.3f}')
if after_cut is not None:
    for c, label in ((True, 'within 8 frames of a cut'), (False, 'other frames')):
        on, off = split[('on', c)], split[('off', c)]
        frames_c = sum(1 for i in range(1, n) if i < len(after_cut) and after_cut[i] == c)
        if off[2] and off[0]:
            print(f'{label}: {frames_c} frames, on/off changed share {on[0]/off[0]:.3f} (on {on[0]/on[2]:.4f}, off {off[0]/off[2]:.4f}), '
                  f'mean |dY| {on[1]/off[1]:.3f}')
