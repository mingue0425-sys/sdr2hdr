"""Pick crops of a video where highlight recovery has the most to do while things move.

Reads the luma of the whole video at a quarter of its width (ffmpeg, --fps samples per second), and scores every
crop window on the 32-pixel grid (HDRSample needs crops there) and every --seconds long stretch by

    near-clipped pixels (luma >= --near, limited-range codes) + 4 x those of them that changed by 6 codes or more
    since the previous sample

so moving speculars, lights and reflections count more than a steady white wall. Prints the best --count
crops, one per line, as "x,y,w,h from" (pixels at full size, seconds), best first; two picks never share a
stretch of time and a window. Nothing is printed for a video with no near-clipped pixels.

    python3 -I find_crops.py VIDEO [--size 1024x576] [--seconds 2] [--count 2] [--fps 2] [--near 222]
"""
import argparse
import json
import subprocess
import sys

import numpy as np

GRID = 32


def probe(video):
    out = subprocess.run(['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
                          'stream=width,height', '-of', 'json', video],
                         capture_output=True, check=True, stdin=subprocess.DEVNULL).stdout
    s = json.loads(out)['streams'][0]
    return int(s['width']), int(s['height'])


def samples(video, qw, qh, fps):
    cmd = ['ffmpeg', '-v', 'error', '-nostdin', '-i', video, '-vf',
           f'fps={fps},scale={qw}:{qh}:flags=area,format=gray', '-f', 'rawvideo', '-']
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stdin=subprocess.DEVNULL)
    n = qw * qh
    try:
        while True:
            b = p.stdout.read(n)
            if len(b) < n:
                break
            yield np.frombuffer(b, np.uint8).reshape(qh, qw).astype(np.int16)
    finally:
        p.stdout.close()
        p.wait()


def window_sums(m, bw, bh, step):
    ii = np.zeros((m.shape[0] + 1, m.shape[1] + 1))
    ii[1:, 1:] = m.cumsum(0).cumsum(1)
    ys = np.arange(0, m.shape[0] - bh + 1, step)
    xs = np.arange(0, m.shape[1] - bw + 1, step)
    s = ii[ys[:, None] + bh, xs[None, :] + bw] - ii[ys[:, None], xs[None, :] + bw] \
        - ii[ys[:, None] + bh, xs[None, :]] + ii[ys[:, None], xs[None, :]]
    return s, ys, xs


def find(video, size=(1024, 576), seconds=2.0, count=2, fps=2.0, near=222):
    W, H = probe(video)
    cw, ch = size
    if cw > W or ch > H:
        raise SystemExit(f'crop {cw}x{ch} is larger than the video ({W}x{H})')
    f = 4
    qw, qh = W // f // 2 * 2, H // f // 2 * 2
    step = GRID // f
    bw, bh = cw // f, ch // f
    scores, prev = [], None
    for g in samples(video, qw, qh, fps):
        hot = g >= near
        moving = hot & (np.abs(g - prev) >= 6) if prev is not None else np.zeros_like(hot)
        s, ys, xs = window_sums(hot.astype(float) + 4 * moving, bw, bh, step)
        scores.append(s)
        prev = g
    if not scores:
        return []
    S = np.stack(scores)                      # time, y, x
    k = max(1, int(round(seconds * fps)))
    c = np.concatenate([np.zeros((1,) + S.shape[1:]), S.cumsum(0)])
    run = c[k:] - c[:-k] if len(S) >= k else c[-1:] - c[:1]
    picks = []
    run = run.copy()
    for _ in range(count):
        t, iy, ix = np.unravel_index(np.argmax(run), run.shape)
        if run[t, iy, ix] <= 0:
            break
        # full-size coordinates on the 32-px grid, inside the frame
        x = min(int(xs[ix]) * f, (W - cw) // GRID * GRID)
        y = min(int(ys[iy]) * f, (H - ch) // GRID * GRID)
        picks.append((x, y, cw, ch, round(t / fps, 2)))
        # no second pick that overlaps this one in both time and space
        t0, t1 = max(0, t - k + 1), t + k
        oy = np.abs(ys[:, None] - ys[iy]) < bh
        ox = np.abs(xs[None, :] - xs[ix]) < bw
        run[t0:t1][:, oy & ox] = -1
    return picks


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('video')
    ap.add_argument('--size', default='1024x576')
    ap.add_argument('--seconds', type=float, default=2.0)
    ap.add_argument('--count', type=int, default=2)
    ap.add_argument('--fps', type=float, default=2.0)
    ap.add_argument('--near', type=int, default=222)
    a = ap.parse_args(argv)
    size = tuple(int(v) for v in a.size.lower().split('x'))
    for x, y, w, h, t in find(a.video, size, a.seconds, a.count, a.fps, a.near):
        print(f'{x},{y},{w},{h} {t}')


if __name__ == '__main__':
    sys.exit(main())
