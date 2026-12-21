"""Splits the deblock's change on a crop by the source's 3x3 code range (<=1, 2, >=3 codes), and draws a sheet.

Input: HDRSample --source-study ... --on-deblock 64 --dump-dir DUMP/tT --dump-frames 1, one run per time T.
Usage: python3 -I scripts/deblock_edge_buckets.py DUMP OUT_DIR T [T ...]   (1024x576 crops; PANEL=deblock-64t for another panel)
Sheet, top: source | deblocked stored | |change| x 64. Bottom: both enhanced 40x around a 49-px box mean |
pixels whose 3x3 source range is >= 3 codes (edges, windows).
"""
import os, sys, json, subprocess, numpy as np
d = sys.argv[1]; out = sys.argv[2]
panel = os.environ.get('PANEL', 'deblock-64')
os.makedirs(out, exist_ok=True)
W, H = 1024, 576
def box(x, r):
    k = 2*r+1; p = np.pad(x, r, mode='edge')
    c = np.vstack([np.zeros((1, p.shape[1])), p.cumsum(0)]); x1 = (c[k:] - c[:-k]) / k
    c = np.hstack([np.zeros((x1.shape[0], 1)), x1.cumsum(1)]); return (c[:, k:] - c[:, :-k]) / k
def lap(v):
    p = np.pad(v, 1, mode='edge')
    return np.abs(4*v - p[:-2,1:-1] - p[2:,1:-1] - p[1:-1,:-2] - p[1:-1,2:])
def rng3(v):
    p = np.pad(v, 1, mode='edge'); st = np.stack([p[i:i+H, j:j+W] for i in range(3) for j in range(3)])
    return st.max(0) - st.min(0)
res = {}
rows = []
for t in sys.argv[3:]:
    s = np.fromfile(f'{d}/t{t}/src-0000.u8', np.uint8).reshape(H, W).astype(np.float64)
    st = np.fromfile(f'{d}/t{t}/{panel}.stored-0000.f32', np.float32).reshape(H, W).astype(np.float64)
    off = np.fromfile(f'{d}/t{t}/off-0000.f32', np.float32).reshape(H, W).astype(np.float64)
    on = np.fromfile(f'{d}/t{t}/{panel}-0000.f32', np.float32).reshape(H, W).astype(np.float64)
    r = rng3(s); delta = np.abs(st - s)
    # flat mask as in FlatAreaMetrics: aligned 32x32 source block spans <= 1 code (crop origin is on the grid)
    b = s.reshape(H//32, 32, W//32, 32); span = (b.max((1,3)) - b.min((1,3))) <= 1
    flat = np.repeat(np.repeat(span, 32, 0), 32, 1)
    ls, ld, lo, ln = lap(s), lap(st), lap(off), lap(on)
    for name, m in [('<=1', r <= 1), ('2', r == 2), ('>=3', r >= 3)]:
        for mask_name, mm in [('all', m), ('nonflat', m & ~flat)]:
            if mm.sum() == 0: continue
            rows.append(dict(t=t, bucket=name, mask=mask_name, share=float(mm.mean()),
                meanDelta=float(delta[mm].mean()), changed=float((delta[mm] > 0.05).mean()), p99Delta=float(np.percentile(delta[mm], 99)),
                lapSrc=float(ls[mm].mean()), lapStored=float(ld[mm].mean()), lapOff=float(lo[mm].mean()), lapOn=float(ln[mm].mean())))
    # sheet: source | deblocked stored | |delta| x 64, each enhanced 40x around the 49-box mean like enhance.py
    def enh(v): return np.clip(0.5 + (v - box(v, 24)) / 255 * 40, 0, 1)
    gap = np.ones((H, 6))
    top = np.hstack([s / 255, gap, st / 255, gap, np.clip(delta * 0.25, 0, 1)])
    bot = np.hstack([enh(s), gap, enh(st), gap, (r >= 3).astype(float)])
    img = np.vstack([top, np.ones((6, top.shape[1])), bot])
    b8 = (img * 255).round().astype(np.uint8)
    subprocess.run(['ffmpeg','-v','error','-y','-f','rawvideo','-pix_fmt','gray','-s',f'{img.shape[1]}x{img.shape[0]}','-i','-',f'{out}/skyline-t{t}-{panel}.png'], input=b8.tobytes(), check=True)
json.dump(rows, open(f'{out}/buckets.json', 'w'), indent=1)
for r_ in rows:
    print(f"t{r_['t']:>2} {r_['bucket']:>4} {r_['mask']:>7} share {r_['share']:.3f} meanΔ {r_['meanDelta']:.3f} changed {r_['changed']:.3f} p99Δ {r_['p99Delta']:.3f} lap src {r_['lapSrc']:.3f} → {r_['lapStored']:.3f} ({(r_['lapStored']/r_['lapSrc']-1)*100:+.1f}%)  out {r_['lapOff']:.3f} → {r_['lapOn']:.3f} ({(r_['lapOn']/r_['lapOff']-1)*100:+.1f}%)")
