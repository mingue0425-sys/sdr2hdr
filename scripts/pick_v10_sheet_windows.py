"""Picks the Validation windows for the v10 comparison sheets (Task 22; spec "Judged by eye", plan Deviation 6).

Candidates: Validation pairs of data_video/youtube-4k-v10/manifest.json that the aligner accepted
(results/youtube-lut-v2/window-offsets.json) and whose renditions start at the same frame
(sdrMinusHDRStartSeconds == 0), because the sheet renderer does not offset the master.

Only the HLG master is decoded, at 2 s and 7 s (the sheet times), area-downscaled to 256x144, rgb48le, limited ->
full range with the BT.2020 matrix (fit_youtube_trim's frame convention). The master is HLG display light at a
1000-nit peak (fit_youtube_trim.master x 1000 nits, linear BT.2020); pixels below 0.5 nits are not counted
(v10_joint_table.frame_data's master floor). Per window, over both frames:
- skin share: v10_joint_table's skin, master ICtCp hue SKIN_HUE (104..124 deg) and 1 - min/Y SKIN_SAT (0.1..0.8);
- outside-BT.709 share: v10_joint_table.outside(...)['709'] < -0.01 (BT.709 channel min below -1% of Y).

Picked: the three windows with the largest skin share, then the three with the largest outside-BT.709 share among
the rest (six distinct windows); ties go to the smaller pair ID. Written to .build/tmp/v10-sheet-windows.txt, one
window per line: `<pair id> <skin|outside709> <skin share> <outside share>` (comment lines start with #).

Any non-Validation pair is refused (SystemExit) before a path is opened, as is media resolving into the v10 Test
folder (data_video/youtube-v10-sections) or the private folders (data_video/4K, data_video/HDR_SDR_pairs_4K_*).
Resumable: per-window shares are kept under .build/tmp/v10-sheet-windows/<pair id>.json.

Usage: python3 -I scripts/pick_v10_sheet_windows.py REPO_ROOT
"""
import json
import os
import subprocess
import sys

import numpy as np

sys.dont_write_bytecode = True
ANALYSIS = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'dataset', 'analysis')
sys.path.insert(0, ANALYSIS)
import fit_youtube_trim as trim  # noqa: E402
import v10_colour as vc  # noqa: E402
import v10_joint_table as vj  # noqa: E402

MANIFEST = 'data_video/youtube-4k-v10/manifest.json'
OFFSETS = 'results/youtube-lut-v2/window-offsets.json'
OUTPUT = '.build/tmp/v10-sheet-windows.txt'
CACHE = '.build/tmp/v10-sheet-windows'
TIMES = (2.0, 7.0)
SIZE = '256:144'
MASTER_FLOOR = 0.5 / 1000          # relative to the 1000-nit peak (v10_joint_table.frame_data)
OUTSIDE_709 = -0.01
PER_RULE = 3
FORBIDDEN = ('youtube-v10-sections', '4K')


def eligible(manifest, offsets):
    """Validation pairs, aligner-accepted, renditions starting at the same frame; manifest order."""
    accepted = {w['pairID'] for w in offsets['windows'] if w.get('accepted') is True}
    return [p for p in manifest['pairs']
            if p.get('split') == 'validation' and p['id'] in accepted and p.get('sdrMinusHDRStartSeconds') == 0]


def master_path(manifest_path, pair):
    """The master's path; refuses a non-Validation pair and media outside the allowed folders."""
    if pair.get('split') != 'validation':
        raise SystemExit(f"{pair.get('id')}: split {pair.get('split')!r} refused; only Validation may be decoded")
    path = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(manifest_path)), pair['hdr']))
    parts = path.split(os.sep)
    if 'data_video' in parts:
        top = parts[parts.index('data_video') + 1] if parts.index('data_video') + 1 < len(parts) else ''
        if top in FORBIDDEN or top.startswith('HDR_SDR_pairs_4K'):
            raise SystemExit(f"{pair['id']}: {path} is in a folder that must not be opened")
    return path


def decode_frame(path, seconds):
    """HLG master R'G'B' in [0, 1] at `seconds`, 256x144 area downscale (fit_youtube_trim._frame's filter)."""
    raw = subprocess.check_output([
        'ffmpeg', '-hide_banner', '-nostdin', '-loglevel', 'error', '-ss', f'{seconds:.3f}', '-i', path,
        '-frames:v', '1', '-vf', f'scale={SIZE}:flags=area:in_range=tv:out_range=pc:in_color_matrix=bt2020,format=rgb48le',
        '-f', 'rawvideo', 'pipe:1'])
    return np.frombuffer(raw, dtype='<u2').reshape(144, 256, 3).astype(np.float64) / 65535


def frame_counts(signal):
    """(skin pixels, outside-BT.709 pixels, counted pixels) of one HLG master frame."""
    m = trim.master(np.asarray(signal, float).reshape(-1, 3))
    ym = m @ trim.L2020
    keep = ym > MASTER_FLOOR
    m, ym = m[keep] * vj.PEAK, ym[keep] * vj.PEAK
    if not len(m):
        return 0, 0, 0
    hue = np.degrees(vc.tp(vc.ictcp(m))[3])
    sat = 1 - m.min(1) / np.maximum(ym, 1e-12)
    skin = (hue >= vj.SKIN_HUE[0]) & (hue <= vj.SKIN_HUE[1]) & (sat >= vj.SKIN_SAT[0]) & (sat <= vj.SKIN_SAT[1])
    outside = vj.outside(m, ym)['709'] < OUTSIDE_709
    return int(skin.sum()), int(outside.sum()), int(len(m))


def window_shares(manifest_path, pair, frame=decode_frame):
    """(skin share, outside-BT.709 share) over the window's frames at TIMES."""
    path = master_path(manifest_path, pair)
    totals = np.zeros(3)
    for seconds in TIMES:
        totals += frame_counts(frame(path, seconds))
    return (totals[0] / totals[2], totals[1] / totals[2]) if totals[2] else (0.0, 0.0)


def choose(shares, per_rule=PER_RULE):
    """Top `per_rule` by skin share, then top `per_rule` by outside share among the rest; ties by pair ID."""
    skin = sorted(shares, key=lambda k: (-shares[k][0], k))[:per_rule]
    outside = sorted((k for k in shares if k not in skin), key=lambda k: (-shares[k][1], k))[:per_rule]
    return skin, outside


def write(path, skin, outside, shares, header=()):
    with open(path, 'w') as f:
        for line in header:
            f.write(f'# {line}\n')
        f.write('# pair_id rule skin_share outside709_share\n')
        for rule, ids in (('skin', skin), ('outside709', outside)):
            for k in ids:
                f.write(f'{k} {rule} {shares[k][0]:.4f} {shares[k][1]:.4f}\n')


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__.rsplit('Usage: ', 1)[1])
    root = os.path.abspath(sys.argv[1])
    manifest_path = os.path.join(root, MANIFEST)
    with open(manifest_path) as f:
        manifest = json.load(f)
    with open(os.path.join(root, OFFSETS)) as f:
        offsets = json.load(f)
    pairs = eligible(manifest, offsets)
    os.makedirs(os.path.join(root, CACHE), exist_ok=True)
    shares = {}
    for n, pair in enumerate(pairs, 1):
        cache = os.path.join(root, CACHE, f"{pair['id']}.json")
        if os.path.exists(cache):
            with open(cache) as f:
                shares[pair['id']] = tuple(json.load(f)['shares'])
            continue
        shares[pair['id']] = window_shares(manifest_path, pair)
        with open(cache, 'w') as f:
            json.dump({'pairID': pair['id'], 'times': TIMES, 'shares': shares[pair['id']]}, f)
        print(f"{n}/{len(pairs)} {pair['id']}: skin {shares[pair['id']][0]:.4f}, outside709 {shares[pair['id']][1]:.4f}",
              flush=True)
    skin, outside = choose(shares)
    out = os.path.join(root, OUTPUT)
    write(out, skin, outside, shares, header=(
        f'v10 sheet windows: {len(pairs)} eligible Validation windows of {MANIFEST} (aligner-accepted, '
        'sdrMinusHDRStartSeconds == 0), master shares at 2 s and 7 s',))
    with open(out) as f:
        sys.stdout.write(f.read())


if __name__ == '__main__':
    main()
