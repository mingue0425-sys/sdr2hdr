"""v10 pair-quality rule (spec "Data hygiene") and the frozen Tune HLG->SDR conversion it compares against.

Rule (fixed in docs/superpowers/specs/2026-11-16-calibrated-v10-youtube-design.md, derived in v10_pair_qa.py, record
v10-pair-qa-v1.json):
- unit: the upload; frames at 2.25 / 5.25 / 8.25 s of HLG content time in each window used, the SDR frame at the same
  content time; 256x144 area downscale, limited -> full range (bt709 matrix for SDR, bt2020 for HLG), exactly as
  fit_youtube_trim._frame. A frame pair whose luma planes correlate below 0.9 is dropped.
- dark bias: mean (predicted SDR - actual SDR) x 255 over the three channels, over pixels with HLG code luma (BT.2020
  weights) < 0.15, pixels black in both renditions excluded, pooled over the upload's kept frames. Fail if > 4.5 in
  magnitude (strict).
- fallback below 500 dark pixels: share8, the share of standard-sample pixels (largest channel in 0.02...0.99 in both
  renditions) whose largest |error| exceeds 8 levels; fail if > 0.54. Here every sample pixel counts (the spike pooled
  every second one per upload, which a per-window cache cannot reproduce).
- unchecked (kept, listed) if fewer than 3 frame pairs survive the correlation check.
- conversion: three 17^3 HLG->SDR tables (v10_pair_qa / v10_table_refit: 64^3 cells, upload weight 1e5, ridge 1,
  smoothing 10) fitted on the trim fit's cached Tune frames. Tune windows use the louoSound fit per upload (without
  that upload and without OUTLIER; for OUTLIER itself, the 31 sound uploads); Validation and Test use FROZEN, fitted
  once on the 31 sound Tune uploads.
- SDR frame search (owner, 2026-11-17, gate b; spec "Data hygiene" -> "Frames"): on Tune and Validation the windows
  are 59.94 fps but the aligner's offset moves in 1/30 s steps, so for each HLG frame the SDR frames at k = -2...+2
  frame periods around the aligner's frame are compared and the one whose luma correlates best with the HLG frame's
  is used (ties: smallest |k|, then negative k). The 0.9 filter applies to the chosen frame. The Test takes one SDR
  frame per HLG frame at the manifest offset (radius 0).

Commands
  python3 -I dataset/analysis/v10_pair_quality.py freeze ROOT
  python3 -I dataset/analysis/v10_pair_quality.py tune-cached ROOT
  python3 -I dataset/analysis/v10_pair_quality.py windows ROOT --split tune|validation|test [--offsets FILE] [--uploads ID,...]
freeze and tune-cached read only the cached .npy frames. windows decodes 3 frames per window and role into memory
(numbers only, no picture written), plus the 5 SDR candidates of each frame on Tune/Validation (one ffmpeg call,
anchored on the SDR file's packet times, read once per file with its frame rate), caches each window's sums under
CACHE/<split>/<pairID>.sdr-search-2.json (Tune, Validation; files of the method without a search,
<pairID>.json, are left beside them and never read) or CACHE/test/<pairID>.json, and writes the split's section of
RECORD once every window is done. The manifest is chosen by split (MANIFESTS); the Test split refuses an opened Test
(test-opened.json beside its manifest) and takes no aligner offsets.
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys
import warnings
from fractions import Fraction

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import v10_pair_qa as qa  # noqa: E402
import v10_table_refit as tr  # noqa: E402

DARK = 0.15
THRESHOLD = 4.5
FALLBACK_PIXELS = 500
SHARE8_THRESHOLD = 0.54
MIN_FRAMES = 3
CORRELATION = 0.9
TIMES = (2.25, 5.25, 8.25)
SIZE = (256, 144)
CACHE = '.build/tmp/v10-pair-quality'
RECORD = 'dataset/analysis/v10-pair-quality-v1.json'
FROZEN = 'dataset/analysis/youtube-hlg-to-sdr-v1.json'
SOURCE_RECORD = 'dataset/analysis/v10-pair-qa-v1.json'
OUTLIER = tr.OUTLIER
SPLITS = ('tune', 'validation', 'test')
MANIFESTS = {'tune': 'data_video/youtube-4k-v3/manifest.json',
             'validation': 'data_video/youtube-4k-v3/manifest.json',
             'test': 'data_video/youtube-v10-sections/manifest.json'}
SEARCH_RADIUS = 2
SEARCH_CRITERION = 'max luma correlation'
assert DARK == qa.DARK


# ---------------------------------------------------------------- the rule

def frame_parts(pred_sdr, sdr, hlg):
    """One frame's sums (not means): dark-band error sum and count, share8 counts, luma correlation."""
    pred, s, h = (np.asarray(a, np.float64).reshape(-1, 3) for a in (pred_sdr, sdr, hlg))
    d = (pred - s) * 255
    sm, hm = s.max(-1), h.max(-1)
    dark = (h @ trim.L2020 < DARK) & ~((sm == 0) & (hm == 0))
    sample = (sm > qa.SAMPLE_LO) & (hm > qa.SAMPLE_LO) & (sm < qa.SAMPLE_HI) & (hm < qa.SAMPLE_HI)
    with np.errstate(invalid='ignore', divide='ignore'):
        correlation = float(np.corrcoef(s @ trim.L709, h @ trim.L2020)[0, 1])
    return {'darkSum': float(d[dark].sum()), 'darkCount': int(dark.sum()),
            'share8Over': int((np.abs(d[sample]).max(-1) > qa.TOL).sum()),
            'share8Count': int(sample.sum()), 'correlation': None if np.isnan(correlation) else correlation}


def verdict(parts):
    """Pool an upload's frames (those correlating >= 0.9) and apply the rule."""
    kept = [p for p in parts if p['correlation'] is not None and p['correlation'] >= CORRELATION]
    dark_n = sum(p['darkCount'] for p in kept)
    sample_n = sum(p['share8Count'] for p in kept)
    out = {'statistic': None, 'value': None, 'verdict': 'unchecked', 'framesKept': len(kept),
           'framesTotal': len(parts), 'darkPixels': dark_n, 'samplePixels': sample_n}
    if len(kept) < MIN_FRAMES:
        return out
    if dark_n >= FALLBACK_PIXELS:
        value = sum(p['darkSum'] for p in kept) / (3 * dark_n)
        out.update(statistic='darkBias', value=value, verdict='fail' if abs(value) > THRESHOLD else 'pass')
    elif sample_n:
        value = sum(p['share8Over'] for p in kept) / sample_n
        out.update(statistic='share8', value=value, verdict='fail' if value > SHARE8_THRESHOLD else 'pass')
    return out


def best_k(candidates):
    """The shift k of the candidate ({k: frame_parts}) with the highest luma correlation; ties go to the smallest
    |k|, then to the negative k. Undefined correlations are never chosen; if every one is, k = 0."""
    best = None
    for k in sorted(candidates, key=lambda k: (abs(k), k)):
        c = candidates[k]['correlation']
        if c is not None and (best is None or c > candidates[best]['correlation']):
            best = k
    return 0 if best is None else best


def sdr_frame_search(split):
    """The split's SDR frame method, as recorded in its window caches and record section."""
    if split == 'test':
        return {'radiusFrames': 0}
    return {'radiusFrames': SEARCH_RADIUS, 'criterion': SEARCH_CRITERION}


def method_of(document):
    """The SDR frame method a cache or section was made with; the method before 2026-11-17 recorded none and had no
    search."""
    return document.get('sdrFrameSearch', {'radiusFrames': 0})


# ---------------------------------------------------------------- windows and frames

def sdr_seconds(hlg_seconds, split, offset_entry=None, pair=None):
    """SDR content time of the frame at HLG content time hlg_seconds (None: the aligner rejected the window)."""
    if split == 'test':
        return hlg_seconds - pair['sdrMinusHDRStartSeconds']
    e = offset_entry
    if not e or e.get('accepted') is not True:
        return None
    return hlg_seconds + e['hdrFirstSeconds'] - e['coarseOffsetSeconds'] - e['sdrFirstSeconds']


def windows_for(split, manifest_pairs, offsets=None):
    """The split's windows that give frames: Tune/Validation only aligner-accepted ones, Test every listed one."""
    pairs = [p for p in manifest_pairs if p['split'] == split]
    if split == 'test':
        return pairs
    if offsets is None:
        raise ValueError(f'{split} windows need the aligner offsets')
    return [p for p in pairs if (offsets.get(p['id']) or {}).get('accepted') is True]


def frame_command(path, seconds, matrix, frames=1):
    """fit_youtube_trim._frame's ffmpeg arguments (landscape) for one frame of `path`, rgb48le to a pipe. With
    frames > 1: that many consecutive frames from the first at or after `seconds`, none dropped or repeated."""
    command = ['ffmpeg', '-hide_banner', '-nostdin', '-loglevel', 'error', '-ss', f'{seconds:.3f}',
               '-i', path, '-frames:v', str(frames), '-vf',
               f'scale={SIZE[0]}:{SIZE[1]}:flags=area:in_range=tv:out_range=pc:in_color_matrix={matrix},'
               'format=rgb48le', '-f', 'rawvideo', 'pipe:1']
    if frames > 1:
        command[command.index('-vf'):command.index('-vf')] = ['-fps_mode', 'passthrough']
    return command


def decode(path, seconds, matrix, frames=1):
    """One frame (or `frames` consecutive ones, stacked) as R'G'B' in 0...1 (float64), in memory only."""
    result = subprocess.run(frame_command(path, seconds, matrix, frames), capture_output=True)
    size = SIZE[0] * SIZE[1] * 3 * 2 * frames
    if result.returncode or len(result.stdout) != size:
        message = result.stderr.decode(errors='replace').strip()[-400:]
        raise SystemExit(f'frame decode failed: {path} at {seconds:.3f} s, {frames} frame(s) (exit '
                         f'{result.returncode}, {len(result.stdout)} of {size} bytes): {message}')
    out = np.frombuffer(result.stdout, dtype='<u2').reshape(frames, SIZE[1], SIZE[0], 3).astype(np.float64) / 65535
    return out[0] if frames == 1 else out


SDR_HEADERS = {}     # path -> {'rate': Fraction, 'pts': [Fraction seconds from the start]}, read once per file


def header_command(path):
    """ffprobe of the video stream's frame rate and time base, the start time and every packet's pts (no decode)."""
    return ['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
            'format=start_time:stream=r_frame_rate,avg_frame_rate,time_base:packet=pts', '-of', 'json', path]


def sdr_header(path):
    """The SDR window file's frame rate (r_frame_rate, else avg_frame_rate) and its frames' presentation times in
    seconds from the start (the time base -ss counts in), read once per file. Stops if the read fails."""
    if path in SDR_HEADERS:
        return SDR_HEADERS[path]
    result = subprocess.run(header_command(path), capture_output=True)
    try:
        if result.returncode:
            raise ValueError(f'exit {result.returncode}: {result.stderr.decode(errors="replace").strip()[-400:]}')
        document = json.loads(result.stdout)
        stream = document['streams'][0]
        rate = None
        for key in ('r_frame_rate', 'avg_frame_rate'):
            try:
                rate = Fraction(stream[key])
            except (KeyError, ValueError, ZeroDivisionError):
                continue
            if rate > 0:
                break
            rate = None
        if rate is None:
            raise ValueError(f'no frame rate in {stream}')
        base = Fraction(stream['time_base'])
        start = Fraction(document.get('format', {}).get('start_time', '0'))
        pts = sorted(Fraction(p['pts']) * base - start for p in document['packets'])
        if len(pts) < 2 * SEARCH_RADIUS + 1:
            raise ValueError(f'{len(pts)} packets')
    except (ValueError, KeyError, IndexError, TypeError, ZeroDivisionError) as error:
        raise SystemExit(f'SDR header read failed: {path} ({error}); stopping, the record section is not written')
    SDR_HEADERS[path] = header = {'rate': rate, 'pts': pts}
    return header


def sdr_candidates(path, seconds, radius):
    """The SDR frames k = -radius...+radius around the frame `decode(path, seconds)` gives (the first frame at or
    after the .3f seek time), from one ffmpeg call. The call seeks halfway between frame i0-radius and the one before
    it, read from the file's packet times, so its first frame is i0-radius whatever the gaps between frames (whole
    milliseconds, 16 or 17 at 59.94 fps). Returns (times in seconds, frames stacked, the file's frame rate)."""
    header = sdr_header(path)
    pts, period = header['pts'], 1 / header['rate']
    seek0 = Fraction(f'{seconds:.3f}')
    i0 = next((i for i, p in enumerate(pts) if p >= seek0), None)
    if i0 is None or i0 - radius < 0 or i0 + radius >= len(pts):
        raise SystemExit(f'{path}: the SDR frames {-radius}...+{radius} around {seconds:.3f} s are not all in the '
                         f'file ({len(pts)} frames); stopping')
    times = pts[i0 - radius:i0 + radius + 1]
    if any(not period / 2 < b - a < 3 * period / 2 for a, b in zip(times, times[1:])):
        raise SystemExit(f'{path}: the SDR frames around {seconds:.3f} s are not one frame period ({float(period):.6f}'
                         f' s at {header["rate"]} fps) apart: {[float(t) for t in times]}; stopping')
    j = i0 - radius
    before = pts[j - 1] if j else pts[j] - period
    seek = max(float(round((before + times[0]) / 2, 3)), 0.0)
    if not before < Fraction(f'{seek:.3f}') <= times[0]:
        raise SystemExit(f'{path}: no .3f seek time selects the SDR frame at {float(times[0]):.6f} s; stopping')
    return [float(t) for t in times], decode(path, seek, 'bt709', len(times)), header['rate']


# ---------------------------------------------------------------- conversions

def sha256_file(path):
    with open(path, 'rb') as f:
        return hashlib.sha256(f.read()).hexdigest()


def tables_sha256(tables):
    return hashlib.sha256(np.stack([np.asarray(t, '<f8') for t in tables]).tobytes()).hexdigest()


def read_json(path):
    with open(path) as f:
        return json.load(f)


def tune_videos(root):
    """tr.tune_videos' upload list (it leaves the manifest file to the garbage collector; its warning is muted)."""
    with warnings.catch_warnings():
        warnings.simplefilter('ignore', ResourceWarning)
        return tr.tune_videos(root)[0]


def write_json(path, value):
    """Strict JSON via a .partial file and os.replace."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    partial = path + '.partial'
    with open(partial, 'w') as f:
        json.dump(qa.clean(value), f, indent=1, allow_nan=False)
    os.replace(partial, path)


def cached_tune(root):
    """Tune uploads (v3 manifest), the 17^3 grid, and the trim-fit cache's frames and equations (no decoding)."""
    videos = tune_videos(root)
    grid = tr.Grid(tr.KNOTS)
    frames, forward, _ = qa.load(root, videos, grid)
    return videos, grid, frames, forward


def freeze(root):
    """Fit the conversion on the sound Tune uploads (all but OUTLIER) and write FROZEN."""
    videos = tune_videos(root)
    sound = [v for v in videos if v != OUTLIER]
    grid = tr.Grid(tr.KNOTS)
    _, forward, _ = qa.load(root, sound, grid)
    stencil = sum(forward[v]['stencil'] for v in sound)
    rhs = sum(forward[v]['rhs'] for v in sound)
    tables = [tr.solve(grid, stencil, rhs[:, c]) for c in range(3)]
    document = {
        'version': 'youtube-hlg-to-sdr-v1',
        'note': "YouTube's HLG->SDR conversion as three 17^3 trilinear tables (SDR R', G', B') over HLG R'G'B', "
                'fitted on the trim fit\'s cached Tune frames of the sound uploads; the pair-quality rule\'s '
                'conversion for Validation and Test (v10_pair_quality.py).',
        'layout': "index (r*17+g)*17+b over HLG R'G'B', knot k at k/16; value: SDR R'G'B' code (0...1)",
        'tables': [t.tolist() for t in tables],
        'uploads': sound, 'excluded': [OUTLIER],
        'settings': {'knots': tr.KNOTS, 'aggregateBins': tr.BINS, 'uploadWeight': tr.TOTAL, 'ridge': tr.RIDGE,
                     'smooth': tr.SMOOTH, 'frameCorrelation': CORRELATION, 'manifest': MANIFESTS['tune'],
                     'frames': '.build/tmp/youtube-trim-fit (9 per upload, 10%...90% of the duration, 256x144)'},
        'sourceRecordSHA256': sha256_file(os.path.join(root, SOURCE_RECORD)),
    }
    write_json(os.path.join(root, FROZEN), document)
    return document


def load_frozen(root):
    tables = [np.asarray(t, np.float64) for t in read_json(os.path.join(root, FROZEN))['tables']]
    if len(tables) != 3 or any(t.shape != (tr.KNOTS ** 3,) for t in tables):
        raise SystemExit(f'{FROZEN}: expected 3 tables of {tr.KNOTS ** 3} values')
    return tables


def tune_cached(root):
    """louoAll and louoSound dark bias per Tune upload on the trim fit's cached frames, and the uploads the rule
    flags under louoSound."""
    videos, grid, frames, forward = cached_tune(root)
    out, verdicts = {}, {}
    for name, exclude in (('louoAll', None), ('louoSound', OUTLIER)):
        tables = qa.transforms(grid, forward, videos, exclude)
        out[name] = {}
        for v in videos:
            parts = [frame_parts(tr.forward_apply(tables[v], h.astype(np.float64).reshape(-1, 3)), s, h)
                     for _, s, h in frames[v]]
            dark_n = sum(p['darkCount'] for p in parts)
            sample_n = sum(p['share8Count'] for p in parts)
            out[name][v] = {'darkBias': sum(p['darkSum'] for p in parts) / (3 * dark_n) if dark_n else None,
                            'darkPixels': dark_n,
                            'share8': sum(p['share8Over'] for p in parts) / sample_n if sample_n else None}
            if name == 'louoSound':
                verdicts[v] = verdict(parts)
    out['flagged'] = sorted(v for v, x in verdicts.items() if x['verdict'] == 'fail')
    out['unchecked'] = sorted(v for v, x in verdicts.items() if x['verdict'] == 'unchecked')
    return out


# ---------------------------------------------------------------- windows run

def load_record(root):
    path = os.path.join(root, RECORD)
    return read_json(path) if os.path.exists(path) else {}


def save_record(root, record):
    record['version'] = 'v10-pair-quality-v1'
    record['rule'] = {'darkHlgCodeLuma': DARK, 'threshold': THRESHOLD, 'fallbackPixels': FALLBACK_PIXELS,
                      'share8Threshold': SHARE8_THRESHOLD, 'minFrames': MIN_FRAMES, 'correlation': CORRELATION,
                      'hlgSeconds': list(TIMES), 'size': list(SIZE)}
    write_json(os.path.join(root, RECORD), record)


def load_offsets(root, path, manifest_path):
    """{pairID: offset entry} and the report's SHA-256; the report must name the manifest's hash."""
    path = os.path.join(root, path)
    report = read_json(path)
    if 'manifestSHA256' not in report:
        raise SystemExit(f'{path} names no manifestSHA256; refusing offsets that cannot be tied to the manifest')
    if report['manifestSHA256'] != sha256_file(manifest_path):
        raise SystemExit(f'{path} was measured on another manifest than {manifest_path}; stopping')
    return {w['pairID']: w for w in report['windows']}, sha256_file(path)


def check_test_manifest(root, manifest_path):
    expected = os.path.realpath(os.path.join(root, MANIFESTS['test']))
    if os.path.realpath(manifest_path) != expected:
        raise SystemExit(f'the Test check reads only {MANIFESTS["test"]}')
    if os.path.exists(os.path.join(os.path.dirname(expected), 'test-opened.json')):
        raise SystemExit('test-opened.json is beside the Test manifest: the Test is opened; refusing')


def conversions(root, split, videos):
    """{video: (tables, conversionSHA256)} and the section's `conversion` entry."""
    if split == 'tune':
        tune, grid, _, forward = cached_tune(root)
        missing = sorted(set(videos) - set(tune))
        if missing:
            raise SystemExit(f'Tune windows of uploads without cached frames: {missing}')
        louo = qa.transforms(grid, forward, tune, OUTLIER)      # always the full sorted list: reproducible tables
        out = {v: (louo[v], tables_sha256(louo[v])) for v in videos}
        return out, {'kind': 'louoSound', 'excluded': [OUTLIER], 'perUpload': {v: s for v, (_, s) in out.items()}}
    tables, sha = load_frozen(root), sha256_file(os.path.join(root, FROZEN))
    return {v: (tables, sha) for v in videos}, {'kind': 'frozen', 'file': FROZEN, 'sha256': sha}


def cache_path(root, split, pair_id):
    """The window's cache file: method-suffixed for the SDR frame search, so the files of the method without a search
    (<pairID>.json) stay beside them unread."""
    radius = sdr_frame_search(split)['radiusFrames']
    name = f'{pair_id}.sdr-search-{radius}.json' if radius else f'{pair_id}.json'
    return os.path.join(root, CACHE, split, name)


def window_parts(root, split, pair, manifest_dir, entry, tables, sha):
    """The window's per-frame sums, from its cache file or decoded now (and cached). With the SDR frame search, each
    frame's sums are the chosen candidate's, with its shift sdrK, its time and every candidate's correlation."""
    method = sdr_frame_search(split)
    path = cache_path(root, split, pair['id'])
    sdr_times = [sdr_seconds(t, split, entry, pair) for t in TIMES]
    if os.path.exists(path):
        cached = read_json(path)
        if method_of(cached) != method:
            raise SystemExit(f'{path} was made with SDR frame search {method_of(cached)}, this run uses {method}; '
                             'a cache of another method is not reused; stopping, nothing deleted')
        if cached['conversionSHA256'] != sha:
            raise SystemExit(f'{path} was computed with another conversion ({cached["conversionSHA256"]}, now '
                             f'{sha}); stopping, nothing deleted')
        if len(cached['frames']) != len(TIMES) or not np.allclose(cached['hlgSeconds'], TIMES, rtol=0, atol=1e-9):
            raise SystemExit(f'{path} holds {len(cached["frames"])} frames at HLG {cached["hlgSeconds"]} s, not '
                             f'{len(TIMES)} at {list(TIMES)} s; stopping, nothing deleted')
        if None in cached['sdrSeconds'] or None in sdr_times or not np.allclose(
                cached['sdrSeconds'], sdr_times, rtol=0, atol=1e-9):
            raise SystemExit(f'{path} was taken at SDR {cached["sdrSeconds"]} s, the current offsets give '
                             f'{sdr_times} s; stopping, nothing deleted')
        return cached['frames']
    hlg_path = os.path.normpath(os.path.join(manifest_dir, pair['hdr']))
    sdr_path = os.path.normpath(os.path.join(manifest_dir, pair['sdr']))
    radius = method['radiusFrames']
    frames, rate = [], None
    for t, st in zip(TIMES, sdr_times):
        hlg = decode(hlg_path, t, 'bt2020')
        pred = tr.forward_apply(tables, hlg.reshape(-1, 3))
        if not radius:
            frames.append(frame_parts(pred, decode(sdr_path, st, 'bt709'), hlg))
        else:
            seconds, sdrs, rate = sdr_candidates(sdr_path, st, radius)
            shifts = range(-radius, radius + 1)
            candidates = {k: frame_parts(pred, sdr, hlg) for k, sdr in zip(shifts, sdrs)}
            k = best_k(candidates)
            frames.append(dict(candidates[k], sdrK=k, sdrFrameSeconds=seconds[k + radius],
                               candidateCorrelations=[candidates[j]['correlation'] for j in shifts],
                               candidateSeconds=seconds))
            del sdrs
        del hlg, pred
    document = {'pairID': pair['id'], 'video': pair['video'], 'split': split, 'conversionSHA256': sha,
                'sdrFrameSearch': method, 'hlgSeconds': list(TIMES), 'sdrSeconds': sdr_times, 'frames': frames}
    if rate is not None:
        document['sdrFrameRate'] = str(rate)
    write_json(path, document)
    return frames


def run_windows(root, split, offsets_path=None, uploads=None):
    if split not in SPLITS:
        raise SystemExit(f'unknown split {split}')
    manifest_path = os.path.join(root, MANIFESTS[split])
    if split == 'test':
        check_test_manifest(root, manifest_path)
        if offsets_path:
            raise SystemExit('the Test uses the manifest offsets; --offsets is refused')
        offsets, offsets_sha = None, None
    elif not offsets_path:
        raise SystemExit(f'{split} windows need --offsets (the aligner offsets)')
    else:
        offsets, offsets_sha = load_offsets(root, offsets_path, manifest_path)
    listed = [p for p in read_json(manifest_path)['pairs'] if p['split'] == split]
    videos = sorted({p['video'] for p in listed})
    if uploads:
        unknown = sorted(set(uploads) - set(videos))
        if unknown:
            raise SystemExit(f'not {split} uploads of {MANIFESTS[split]}: {unknown}')
        videos = sorted(set(uploads))
    pairs = [p for p in windows_for(split, listed, offsets) if p['video'] in videos]
    convert, conversion = conversions(root, split, videos)
    old = load_record(root).get('splits', {}).get(split) if uploads else None
    if old and (old['conversion'].get('kind') != conversion['kind'] or (
            conversion['kind'] == 'frozen' and old['conversion'].get('sha256') != conversion['sha256'])):
        raise SystemExit(f'the {split} section was computed with another conversion; stopping')
    if old and old.get('offsetsSHA256') != offsets_sha:
        raise SystemExit(f'the {split} section was computed with other offsets ({old.get("offsetsSHA256")}, now '
                         f'{offsets_sha}); stopping')
    method = sdr_frame_search(split)
    if old and method_of(old) != method:
        raise SystemExit(f'the {split} section was computed with SDR frame search {method_of(old)}, this run uses '
                         f'{method}; --uploads does not merge into it (a run of the whole split replaces it); stopping')

    by_upload = {v: [] for v in videos}
    manifest_dir = os.path.dirname(manifest_path)
    for n, pair in enumerate(pairs, 1):
        tables, sha = convert[pair['video']]
        entry = offsets.get(pair['id']) if offsets is not None else None
        by_upload[pair['video']] += window_parts(root, split, pair, manifest_dir, entry, tables, sha)
        print(f'{split} {n}/{len(pairs)} {pair["id"]}', flush=True)

    record = load_record(root)
    section = {'manifest': MANIFESTS[split], 'offsetsSHA256': offsets_sha, 'sdrFrameSearch': method, 'uploads': {},
               'windows': [], 'conversion': conversion}
    if old:
        section['uploads'] = {v: x for v, x in old['uploads'].items() if v not in videos}
        section['windows'] = [w for w in old['windows'] if qa.upload_of(w) not in videos]
        if conversion['kind'] == 'louoSound':
            conversion['perUpload'] = dict(old['conversion'].get('perUpload', {}), **conversion['perUpload'])
    section['uploads'].update({v: verdict(by_upload[v]) for v in videos})
    section['uploads'] = dict(sorted(section['uploads'].items()))
    section['windows'] = sorted(set(section['windows']) | {p['id'] for p in pairs})
    section['failed'] = sorted(v for v, x in section['uploads'].items() if x['verdict'] == 'fail')
    section['unchecked'] = sorted(v for v, x in section['uploads'].items() if x['verdict'] == 'unchecked')
    record.setdefault('splits', {})[split] = section
    save_record(root, record)
    return section


# ---------------------------------------------------------------- CLI

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    commands = parser.add_subparsers(dest='command', required=True)
    commands.add_parser('freeze').add_argument('root')
    commands.add_parser('tune-cached').add_argument('root')
    windows = commands.add_parser('windows')
    windows.add_argument('root')
    windows.add_argument('--split', required=True, choices=SPLITS)
    windows.add_argument('--offsets')
    windows.add_argument('--uploads', help='comma-separated upload IDs, merged into the split section')
    args = parser.parse_args(argv)
    root = os.path.abspath(args.root)
    if args.command == 'freeze':
        document = freeze(root)
        print(f'{FROZEN}: {len(document["uploads"])} sound Tune uploads, excluded {document["excluded"]}')
    elif args.command == 'tune-cached':
        result = tune_cached(root)
        record = load_record(root)
        record['tuneCached'] = result
        save_record(root, record)
        for name in ('louoAll', 'louoSound'):
            values = result[name]
            sound = {v: abs(x['darkBias']) for v, x in values.items() if v != OUTLIER}
            worst = max(sound, key=sound.get)
            print(f'{name}: faulty {values[OUTLIER]["darkBias"]:.4f}, sound worst {values[worst]["darkBias"]:.4f} '
                  f'({worst}), {len(values)} uploads')
        print('flagged (louoSound):', result['flagged'], ' unchecked:', result['unchecked'])
    else:
        uploads = [u for u in (args.uploads or '').split(',') if u] or None
        section = run_windows(root, args.split, args.offsets, uploads)
        print(f'{args.split}: {len(section["uploads"])} uploads, {len(section["windows"])} windows, failed '
              f'{section["failed"]}, unchecked {section["unchecked"]}')


if __name__ == '__main__':
    main()
