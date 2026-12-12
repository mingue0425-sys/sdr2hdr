"""Compares HDRSample --temporal-probe with scripts/deblock_temporal_parity.py, frame by frame, and checks the
16-bit tolerance (docs/deblock-eval/TEMPORAL_METAL.md, "Tolerance"). Exits 1 when a sequence breaks it.
Usage: python3 -I scripts/deblock_temporal_compare.py PARITY_DIR [SCENE ...]"""
import json, os, sys
import numpy as np

PIXEL_MAX = 1.5      # codes, any pixel of the output
CELL_MEAN = 0.75     # codes, |mean of (Metal - reference)| over any 8x8 cell of the output (partial cells: their pixels)
CELL_OVER = 0.1      # codes: a cell whose |mean| is above this counts as over
CELL_OVER_SHARE = 0.005  # cells over must stay below this share of the frame's cells ...
CELL_OVER_FRAMES = 1     # ... except in at most this many frames per sequence,
CELL_OVER_PEAK = 0.01    # which must still stay below this share
OFF = 0.1            # codes: a pixel further off than this counts as off
OFF_SHARE = 0.01     # share of the frame's pixels
OFF_FRAMES = 16      # a run of frames with OFF_SHARE or more off must end within this many frames of its start
CELL = 8


def cell_means(e):
    """Mean of e over each 8x8 cell; partial cells at the right and bottom edges divide by their real pixel count."""
    h, w = e.shape
    hh, ww = -(-h // CELL) * CELL, -(-w // CELL) * CELL
    s = np.zeros((hh, ww)); n = np.zeros((hh, ww))
    s[:h, :w] = e; n[:h, :w] = 1
    s = s.reshape(hh // CELL, CELL, ww // CELL, CELL).sum(axis=(1, 3))
    n = n.reshape(hh // CELL, CELL, ww // CELL, CELL).sum(axis=(1, 3))
    return s / n


def frame_stats(reference, metal):
    """reference, metal: one frame's output (h x w, codes). Returns the three measured quantities."""
    e = metal.astype(np.float64) - reference.astype(np.float64)
    cells = np.abs(cell_means(e))
    over = cells > CELL_OVER
    return dict(pixel_max=float(np.abs(e).max()), cell_max=float(cells.max()), cells_over=int(over.sum()),
                cells_over_share=float(over.mean()), off_share=float(np.mean(np.abs(e) > OFF)), cell_map=over)


def check(stats):
    """stats: frame_stats of one sequence, in order. Returns (failures, summary) for the four limits."""
    failures = []
    bad = [i for i, s in enumerate(stats) if s['pixel_max'] > PIXEL_MAX]
    if bad: failures.append(f'pixel max over {PIXEL_MAX} at frames {bad}')
    bad = [i for i, s in enumerate(stats) if s['cell_max'] > CELL_MEAN]
    if bad: failures.append(f'8x8 cell mean over {CELL_MEAN} at frames {bad}')
    high = [i for i, s in enumerate(stats) if s['cells_over_share'] >= CELL_OVER_SHARE]
    if len(high) > CELL_OVER_FRAMES:
        failures.append(f'{CELL_OVER_SHARE:.1%} or more of the cells over {CELL_OVER} in {len(high)} frames '
                        f'(at most {CELL_OVER_FRAMES} allowed): frames {high}')
    bad = [i for i, s in enumerate(stats) if s['cells_over_share'] >= CELL_OVER_PEAK]
    if bad: failures.append(f'{CELL_OVER_PEAK:.1%} or more of the cells over {CELL_OVER} at frames {bad}')
    run = longest = 0
    for i, s in enumerate(stats):
        run = run + 1 if s['off_share'] >= OFF_SHARE else 0
        longest = max(longest, run)
        if run == OFF_FRAMES + 1: failures.append(f'{OFF_SHARE:.0%} or more pixels off by > {OFF} from frame {i - OFF_FRAMES} to {i}')
    summary = (f"pixel max {max(s['pixel_max'] for s in stats):.3f} (<= {PIXEL_MAX}), "
               f"cell mean max {max(s['cell_max'] for s in stats):.4f} (<= {CELL_MEAN}), "
               f"cells over {CELL_OVER} max {max(s['cells_over_share'] for s in stats):.3%} (< {CELL_OVER_PEAK:.1%}), "
               f"frames at {CELL_OVER_SHARE:.1%} or more {len([s for s in stats if s['cells_over_share'] >= CELL_OVER_SHARE])} (<= {CELL_OVER_FRAMES}), "
               f"off > {OFF} max {max(s['off_share'] for s in stats):.2%}, longest run at {OFF_SHARE:.0%} or more {longest} (<= {OFF_FRAMES})")
    return failures, summary


def tile_map(tiles, shape, h, w, tile=64):
    """Per 8x8 cell: True where the cell's 64-px tile has a differing shift. tiles: bool per tile, row-major."""
    rows, cols = -(-h // tile), -(-w // tile)
    t = np.array(tiles, bool).reshape(rows, cols)
    return t.repeat(tile // CELL, 0).repeat(tile // CELL, 1)[: shape[0], : shape[1]]


def main():
    root = sys.argv[1]
    scenes = sys.argv[2:] or sorted(d for d in os.listdir(root) if os.path.isfile(os.path.join(root, d, 'ref.json')))
    worst = 0.0; mismatches = 0; failed = []
    for s in scenes:
        d = os.path.join(root, s)
        ref = json.load(open(os.path.join(d, 'ref.json'))); met = json.load(open(os.path.join(d, 'metal', 'metal.json')))
        w, h = ref['width'], ref['height']
        rows = []; stats = []
        for i, (r, m) in enumerate(zip(ref['decisions'], met['decisions'])):
            o = np.fromfile(os.path.join(d, f'ref-{i:03d}.f32'), np.float32).astype(np.float64)
            mo = np.fromfile(os.path.join(d, 'metal', f'out-{i:03d}.f32'), np.float32).astype(np.float64)
            a = np.fromfile(os.path.join(d, f'refavg-{i:03d}.f32'), np.float32).astype(np.float64)
            ma = np.fromfile(os.path.join(d, 'metal', f'avg-{i:03d}.f32'), np.float32).astype(np.float64)
            e = np.abs(o - mo); ea = np.abs(a - ma)
            st = frame_stats(o.reshape(h, w), mo.reshape(h, w)); stats.append(st)
            worst = max(worst, e.max())
            flags = []
            if r['path'] != m['path']: flags.append(f"path {r['path']}/{m['path']}")
            if r['cut'] != m['cut']: flags.append(f"cut {r['cut']}/{m['cut']}")
            if r['globalShift'] is not None and r['globalShift'] != m.get('globalShift'): flags.append(f"global {r['globalShift']}/{m.get('globalShift')}")
            in_tiles = ''
            if r['tiles'] is not None and r['tiles'] != m.get('tiles'):
                differs = [x != y for x, y in zip(r['tiles'], m.get('tiles') or [])]
                flags.append(f'tiles {sum(differs)} differ')
                if st['cells_over']:
                    in_tiles = f" ({int((st['cell_map'] & tile_map(differs, st['cell_map'].shape, h, w)).sum())} in those tiles)"
            if abs(r['movedShare'] - m['movedShare']) > 1e-9: flags.append(f"moved {r['movedShare']:.4f}/{m['movedShare']:.4f}")
            if abs(r['resetShare'] - m['resetShare']) > 1e-9: flags.append(f"reset {r['resetShare']:.5f}/{m['resetShare']:.5f}")
            mismatches += bool(flags)
            rows.append(f"  {i:2d} {r['path'][0]}{'C' if r['cut'] else ' '} out max {e.max():.2e} p99.9 {np.percentile(e, 99.9):.2e} "
                        f"cell {st['cell_max']:.4f} ({st['cells_over']} over {CELL_OVER}, {st['cells_over_share']:.3%}{in_tiles}) off {st['off_share']:.2%}  avg max {ea.max():.2e}  "
                        f"noise {r['noiseMedian']:.4f}/{m['noiseMedian']:.4f}  gpu {m['gpuMilliseconds']:.1f} ms {'  '.join(flags)}")
        failures, summary = check(stats)
        if ref.get('level', 64) != met.get('level', 64):
            failures.append(f"level {met.get('level', 64)} in Metal, {ref.get('level', 64)} in the reference")
        print(f"{s} ({w} x {h}, level {ref.get('level', 64)})"); print('\n'.join(rows))
        print(f"  tolerance {'FAIL' if failures else 'pass'}: {summary}")
        for f in failures: print(f'    {f}')
        if failures: failed.append(s)
    print(f'worst output difference {worst:.3e} codes, frames with a differing decision: {mismatches}')
    print(f"tolerance: {'FAIL in ' + ', '.join(failed) if failed else 'all sequences pass'}")
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
