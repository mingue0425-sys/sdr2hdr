"""Re-fetches the media of data_video/youtube-4k-v10/manifest.json (Tune and Validation by default), deleted on
2026-11-22 (삭제된_영상_기록.md, 삭제된_영상_목록.tsv), as YouTube section downloads instead of whole uploads.

Every window is rebuilt at the start the manifest recorded, not chosen again:
- per window and rendition, an 14 s section [start - 2, start + 12] of the VP9.2 HLG rendition (format 337) or the
  automatic SDR rendition (format 315), the formats the windows were first cut from, is stream-copied with the source
  timestamps kept (v9's section fetcher, dataset/acquisition/youtube-v9/fetch_sections.py, loaded, not copied);
- the recorded start (hdrStartSeconds / sdrStartSeconds) must be a keyframe of the fresh section (within 2 ms). If it
  is not, YouTube has re-encoded the upload: no other start is picked, the upload is recorded as re-encoded (with the
  fresh keyframes near the recorded start) and skipped, and the run goes on; it exits 2 when any upload was skipped;
- the 10 s window is stream-copied out of the section, rebased to 0 (v9's two-step cut, the same packets as the
  original whole-file cut) and written to the exact path the manifest names; the section is deleted;
- the new file's size is compared with its size in 삭제된_영상_목록.tsv and recorded.

--repair (after a fetch run): the original cut (v2/kchoreo-4k: ffmpeg -ss START -i WHOLE_FILE -c copy -t 10) sometimes
landed on an earlier keyframe than START, so such a window held [k, START + 10] with up to several seconds before the
recorded start (measured 2026-12-11: BQPWd1npLic w20 from 12.412 instead of 16.666, 855 packets, exact size match).
For every file whose size differs from the deleted one, and every window of an upload recorded as re-encoded, repair
fetches [START - LOOKBACK, START + 12] and tries the keyframes in [START - LOOKBACK, START], latest first, cutting
[k, START + 10]; the first cut whose size equals the deleted file's byte for byte replaces the file. A window with no
exact match keeps its recorded-start cut (or stays missing) and is reported.

Requests go through v10's paced yt-dlp call (dataset/acquisition/youtube-v10/fetch_sections.py: --ignore-config,
--no-cache-dir, no cookies or login, PAUSE s apart, a bot check pauses and then stops the run). Sealed IDs are refused
before any request. Free space is checked before every upload. Signed stream URLs are never written or printed.
Only ffprobe (packet headers) and stream copy touch the media.

Usage: python3 -I -B refetch_windows.py REPO_ROOT [--splits tune,validation] [ID ...]
       python3 -I -B refetch_windows.py REPO_ROOT --repair [--splits ...] [ID ...]
       python3 -I -B refetch_windows.py REPO_ROOT --plan          (no requests: uploads, windows and deleted sizes)
"""
import csv
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import time

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
MANIFEST = 'data_video/youtube-4k-v10/manifest.json'
DELETED_LIST = '삭제된_영상_목록.tsv'
RECORD = 'dataset/acquisition/restore-2026-12/refetch-record.json'
WORK = '.build/tmp/refetch'
FORMATS = {'hdr': '337', 'sdr': '315'}
PRE, POST, WINDOW = 2, 2, 10
KEY_TOLERANCE = 0.002          # s; v9's starts_on tolerance
SIZE_WARNING = 0.02            # relative size difference to the deleted file that is printed as a warning
MIN_FREE_KB = 5 * 1024 * 1024
LOOKBACK = 10                  # s; repair sections start this far before the recorded start
DF_VOLUME = '/Volumes/game'
SEALED = {'rTyxh15BCsw', 'LdlEgjn61AE'}


def _load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Reencoded(Exception):
    """The recorded start is not a keyframe of the fresh stream: the upload is not the one the window was cut from."""


# ---------------------------------------------------------------- pure logic (tested)

def window_plan(manifest, manifest_dir, splits):
    """video -> [{pair id, tag, split, files {role: repo-relative path}, starts {role: s}}], in manifest order."""
    plan = {}
    for pair in manifest['pairs']:
        if pair['split'] not in splits:
            continue
        if pair['video'] in SEALED:
            raise SystemExit(f"{pair['video']} is sealed; it is never fetched")
        plan.setdefault(pair['video'], []).append({
            'id': pair['id'], 'tag': pair['id'].rsplit('_', 1)[1], 'split': pair['split'],
            'files': {role: os.path.normpath(os.path.join(manifest_dir, pair[role])) for role in ('hdr', 'sdr')},
            'starts': {role: float(pair[f'{role}StartSeconds']) for role in ('hdr', 'sdr')}})
    return plan


def deleted_sizes(rows):
    """path -> size in bytes, from the rows of 삭제된_영상_목록.tsv."""
    return {row['path']: int(row['size_bytes']) for row in rows}


def keyframe_at(keyframes, start, tolerance=KEY_TOLERANCE):
    return any(abs(k - start) <= tolerance for k in keyframes)


def preroll_candidates(keyframes, start, lookback=LOOKBACK, tolerance=KEY_TOLERANCE):
    """Keyframes a whole-file seek to start could have landed on: in [start - lookback, start], latest first."""
    return sorted((k for k in keyframes if start - lookback <= k <= start + tolerance), reverse=True)


def repair_targets(record, plan, size_on_disk=lambda path: None):
    """(video, window, role) to repair: files whose size differs from the deleted file's, and every window of an
    upload recorded as re-encoded; a file already on disk at the deleted size is never a target."""
    by_path = {r['path']: r for r in record['files']}
    targets = []
    for video, windows in plan.items():
        reencoded = video in record.get('reencoded', {})
        for window in windows:
            for role in ('hdr', 'sdr'):
                row = by_path.get(window['files'][role])
                if row and row.get('deletedBytes') and size_on_disk(window['files'][role]) == row['deletedBytes']:
                    continue
                if reencoded or (row and row.get('deletedBytes') and row.get('bytes') != row['deletedBytes']):
                    targets.append((video, window, role))
    return targets


def size_difference(new, old):
    """Relative difference to the deleted file, or None when its size is unknown."""
    return None if not old else (new - old) / old


# ---------------------------------------------------------------- side effects

def _free_kb():
    return int(subprocess.check_output(['df', '-k', DF_VOLUME]).decode().strip().splitlines()[-1].split()[3])


def _setup(root):
    v10 = _load(os.path.join(HERE, '..', 'youtube-v10', 'fetch_sections.py'), 'fetch_sections_v10')
    v9 = v10.v9
    v10.WORK = WORK
    v10._root[0] = root
    v10.YT_DLP = shutil.which('yt-dlp') or v10.YT_DLP
    v9.PRE, v9.POST = PRE, WINDOW + POST          # v9._section fetches [begin, begin + PRE + POST]
    os.makedirs(f'{root}/{WORK}', exist_ok=True)
    return v10, v9


def _cut(v9, section, start, output):
    """v9's cut: the window from the section's copied timestamps, then rebased to 0 (+faststart)."""
    absolute, partial = output + '.abs.mkv', output + '.partial.mp4'
    offset = start - v9._start_time(section) + 0.001
    v9._ffmpeg('-ss', f'{offset:.4f}', '-t', str(WINDOW), '-i', section, '-map', '0:v:0', '-c', 'copy', '-copyts',
               absolute)
    first = min(v9._packet_times(absolute))
    assert v9.starts_on(first, start), (output, 'window starts at', first, 'not', start)
    v9._ffmpeg('-i', absolute, '-map', '0:v:0', '-c', 'copy', '-avoid_negative_ts', 'make_zero',
               '-bsf:v', 'setts=ts=TS-STARTPTS', '-movflags', '+faststart', partial)
    os.remove(absolute)
    assert abs(v9._start_time(partial)) < 1e-6, (partial, 'start')
    assert v9._duration(partial) >= WINDOW - 0.2, (partial, v9._duration(partial))
    os.replace(partial, output)


def _cut_from(v9, section, first, start, output):
    """[first, start + WINDOW] from the section's copied timestamps, rebased to 0 (the original cut's packets when its
    seek landed on keyframe first)."""
    absolute = output + '.abs.mkv'
    v9._ffmpeg('-ss', f'{first - v9._start_time(section) + 0.001:.4f}', '-t', f'{start + WINDOW - first:.4f}',
               '-i', section, '-map', '0:v:0', '-c', 'copy', '-copyts', absolute)
    assert v9.starts_on(min(v9._packet_times(absolute)), first), (output, 'does not start on', first)
    v9._ffmpeg('-i', absolute, '-map', '0:v:0', '-c', 'copy', '-avoid_negative_ts', 'make_zero',
               '-bsf:v', 'setts=ts=TS-STARTPTS', '-movflags', '+faststart', output)
    os.remove(absolute)
    assert abs(v9._start_time(output)) < 1e-6, (output, 'start')


def repair_window(root, v10, v9, video, window, role, sizes, urls):
    path, start = window['files'][role], window['starts'][role]
    old = sizes.get(path)
    row = {'video': video, 'pair': window['id'], 'split': window['split'], 'role': role, 'path': path,
           'format': FORMATS[role], 'startSeconds': start, 'deletedBytes': old}
    if role not in urls:
        urls[role] = v10._url(video, FORMATS[role])
    section = f"{root}/{WORK}/{video}_{role}_{window['tag']}_repair.mkv"
    v9.PRE, v9.POST = LOOKBACK, WINDOW + POST
    try:
        v9._section(video, FORMATS[role], urls, role, max(0.0, start - LOOKBACK), section)
    finally:
        v9.PRE, v9.POST = PRE, WINDOW + POST
    keys = v9._keyframes(section)
    assert v9.covers(max(v9._packet_times(section)), start), (video, role, window['tag'], 'section too short')
    tried = []
    os.makedirs(os.path.dirname(f'{root}/{path}'), exist_ok=True)
    for first in preroll_candidates(keys, start):
        trial = f"{root}/{WORK}/{video}_{role}_{window['tag']}_from{first}.mp4"
        _cut_from(v9, section, first, start, trial)
        size = os.path.getsize(trial)
        tried.append([first, size])
        if size == old:
            os.replace(trial, f'{root}/{path}')
            row.update(bytes=size, sizeDifference=0.0, firstKeyframeSeconds=first,
                       preRollSeconds=round(start - first, 3), repaired=True)
            break
        os.remove(trial)
    else:
        row['repair'] = 'no exact size match'
        row['tried'] = tried
        if os.path.exists(f'{root}/{path}'):
            row['bytes'] = os.path.getsize(f'{root}/{path}')
            row['sizeDifference'] = size_difference(row['bytes'], old)
    os.remove(section)
    print(video, window['tag'], role, 'repaired: from', row.get('firstKeyframeSeconds'),
          f"pre-roll {row.get('preRollSeconds')} s" if row.get('repaired') else f'NO MATCH, tried {tried}', flush=True)
    return row


def fetch_video(root, v10, v9, video, windows, sizes):
    rows = []
    urls = {}
    for window in windows:
        for role in ('hdr', 'sdr'):
            path, start = window['files'][role], window['starts'][role]
            output = f'{root}/{path}'
            row = {'video': video, 'pair': window['id'], 'split': window['split'], 'role': role, 'path': path,
                   'format': FORMATS[role], 'startSeconds': start, 'deletedBytes': sizes.get(path)}
            if os.path.exists(output):
                row['bytes'] = os.path.getsize(output)
                row['note'] = 'on disk already'
            else:
                if role not in urls:
                    urls[role] = v10._url(video, FORMATS[role])
                os.makedirs(os.path.dirname(output), exist_ok=True)
                section = f"{root}/{WORK}/{video}_{role}_{window['tag']}_section.mkv"
                began = time.monotonic()
                v9._section(video, FORMATS[role], urls, role, max(0.0, start - PRE), section)
                keys = v9._keyframes(section)
                if not keyframe_at(keys, start):
                    os.remove(section)
                    near = [k for k in keys if abs(k - start) <= 6]
                    raise Reencoded(f'{video} {role} {window["tag"]}: recorded start {start} is not a keyframe '
                                    f'of the fresh stream (keyframes near it: {near})')
                last = max(v9._packet_times(section))
                assert v9.covers(last, start), (video, role, window['tag'], 'section ends at', last)
                row['sectionBytes'] = os.path.getsize(section)
                _cut(v9, section, start, output)
                os.remove(section)
                row['bytes'] = os.path.getsize(output)
                row['seconds'] = round(time.monotonic() - began, 1)
            row['sizeDifference'] = size_difference(row['bytes'], row['deletedBytes'])
            if row['sizeDifference'] is not None and abs(row['sizeDifference']) > SIZE_WARNING:
                print(video, role, window['tag'], f"WARNING size {row['bytes']} vs deleted {row['deletedBytes']}",
                      flush=True)
            difference = 'n/a' if row['sizeDifference'] is None else f"{row['sizeDifference']:+.4%}"
            print(video, window['tag'], role, row.get('note') or f"{row['bytes']} B in {row['seconds']} s",
                  f"(deleted {row['deletedBytes']}, diff {difference})", flush=True)
            rows.append(row)
    return rows


def main():
    root = os.path.abspath(sys.argv[1])
    args = sys.argv[2:]
    splits = {'tune', 'validation'}
    if '--splits' in args:
        at = args.index('--splits')
        splits = set(args[at + 1].split(','))
        del args[at:at + 2]
    plan_only = '--plan' in args
    repair_mode = '--repair' in args
    wanted = [a for a in args if not a.startswith('--')]
    manifest = json.load(open(f'{root}/{MANIFEST}'))
    plan = window_plan(manifest, os.path.dirname(MANIFEST), splits)
    stray = sorted(set(wanted) - set(plan))
    if stray:
        raise SystemExit(f'not in the {sorted(splits)} windows of {MANIFEST}: {stray}')
    with open(f'{root}/{DELETED_LIST}', newline='') as handle:
        sizes = deleted_sizes(csv.DictReader(handle, delimiter='\t'))
    videos = [v for v in plan if not wanted or v in wanted]
    total = sum(sizes.get(w['files'][r], 0) for v in videos for w in plan[v] for r in ('hdr', 'sdr'))
    print(f'{len(videos)} uploads, {sum(len(plan[v]) for v in videos)} windows, deleted size {total / 1e9:.2f} GB',
          flush=True)
    if plan_only:
        for v in videos:
            print(v, plan[v][0]['split'], ' '.join(w['tag'] for w in plan[v]))
        return
    v10, v9 = _setup(root)
    record_path = f'{root}/{RECORD}'
    record = json.load(open(record_path)) if os.path.exists(record_path) else {'files': []}
    if repair_mode:
        # Runs beside a fetch run: reads the fetch record, writes its rows to its own file.
        tag = os.environ.get('REPAIR_TAG', '')
        record_path = record_path.replace('.json', f'-repair{tag}.json')
        repaired = json.load(open(record_path)) if os.path.exists(record_path) else {'files': []}
        on_disk = lambda p: os.path.getsize(f'{root}/{p}') if os.path.exists(f'{root}/{p}') else None
        targets = repair_targets(record, {v: plan[v] for v in videos}, on_disk)
        print(len(targets), 'files to repair', flush=True)
        unmatched = []
        for video in dict.fromkeys(t[0] for t in targets):
            urls = {}
            for _, window, role in [t for t in targets if t[0] == video]:
                row = repair_window(root, v10, v9, video, window, role, sizes, urls)
                repaired['files'] = [r for r in repaired['files'] if r['path'] != row['path']] + [row]
                if not row.get('repaired'):
                    unmatched.append(row['path'])
            json.dump(repaired, open(record_path, 'w'), indent=1, ensure_ascii=False)
        print('repair done;', len(unmatched), 'without an exact match:', ' '.join(unmatched), flush=True)
        sys.exit(2 if unmatched else 0)
    record['ytDlp'] = subprocess.run([v10.YT_DLP, '--version'], capture_output=True, text=True).stdout.strip()
    record['ffmpeg'] = subprocess.run(['ffmpeg', '-version'], capture_output=True, text=True).stdout.split('\n')[0]
    record.setdefault('reencoded', {})
    for video in videos:
        free = _free_kb()
        if free < MIN_FREE_KB:
            raise SystemExit(f'free space {free // 1024} MB is below {MIN_FREE_KB // 1024} MB; stopped before {video}')
        try:
            rows = fetch_video(root, v10, v9, video, plan[video], sizes)
            record['reencoded'].pop(video, None)
        except Reencoded as error:
            print('RE-ENCODED, skipped:', error, flush=True)
            record['reencoded'][video] = {'split': plan[video][0]['split'], 'detail': str(error),
                                          'windowsOnDisk': [w['id'] for w in plan[video]
                                                            if all(os.path.exists(f'{root}/{p}')
                                                                   for p in w['files'].values())]}
            rows = []
        record['files'] = [r for r in record['files'] if r['video'] != video] + rows
        os.makedirs(os.path.dirname(record_path), exist_ok=True)
        json.dump(record, open(record_path, 'w'), indent=1, ensure_ascii=False)
    skipped = sorted(v for v in record['reencoded'] if v in videos)
    print('done', len(videos), 'uploads;', len(skipped), 're-encoded and skipped:', ' '.join(skipped), flush=True)
    if skipped:
        sys.exit(2)


if __name__ == '__main__':
    main()
