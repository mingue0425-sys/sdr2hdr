"""Cuts fixed 10 s windows from the 4K YouTube HDR/SDR uploads and writes data_video/youtube-4k-v2/manifest.json for
the calibrated-v7-youtube preset study (docs/superpowers/specs/2026-11-13-calibrated-v7-youtube-design.md).

Same cut as dataset/acquisition/kchoreo-4k/cut_windows.py, decided before any decode:
- windows sit at 20%, 40% and 70% of the duration; each rendition starts at its own keyframe (among HDR keyframes
  in [target - 30 s, target], the one with the nearest SDR keyframe; the SDR starts at that nearest keyframe);
- stream copy (no re-encode), rebased to start at 0, 10 s, mp4; split byte parts are read through ffmpeg's concat
  protocol, so no joined copy is written.

The 69 windows of the first study are not cut again: their pairs keep the ID k4k_<video>_<tag> and point at
../kchoreo-4k/. New windows are y4k_<video>_<tag> under data_video/youtube-4k-v2/<video>/.

Splits are by upload (split_table). Only ffprobe and stream copy touch a Test upload here; nothing is decoded.
Sealed IDs are never opened.

Usage: python3 -I cut_windows.py REPO_ROOT [--check]     (--check prints the split table and opens no media)
"""
import json
import os
import subprocess
import sys

TUNE_FIRST = ['9AUdaAiXoXA', 'fPWoqFuf6OI', 'OeDWcncRfwc', 'jIv-ebTYGrU', 'rjQX-XKilF8', 'xWyeg5qYL2I', 'pxMhfO-0VXk']
VALIDATION_FIRST = ['0FCM13lr2xU', '72EnmzVeOOw', 'BXa_OjjJIDY', 'Yy5W59zJn_A', 'ptNuFAIfykE', 'sQcbGTVzzVQ',
                    'yFTAYXDTjqI', 'BQPWd1npLic', 'fKBftf9P-7U']
# The first study's Test was read once, for v6. It is spent as a holdout.
SPENT_TEST_TO_TUNE = ['a2RiqFAohlo']          # same song as Tune's rjQX-XKilF8
SPENT_TEST_TO_VALIDATION = ['1ids5z_DRPo', 'EEUR2TRM9XQ', 'ShWikZ_Kbnk', 'uTsDU-BrS0U', 'Zsm9Sf4D9LY', 'nI6Zp5P13Ow']
# Splits inherited from open-content v2; FSNu3wW0vsk is the same song as Tune's 4I4X0VjUeOw.
INHERITED_TUNE = ['4I4X0VjUeOw', 'WSMX4_qI_Hg', 'uNMiKwHot0I', 'aAmajD-DzTY', 'FSNu3wW0vsk']
INHERITED_VALIDATION = ['HWOzx_hIGZs', 'ivDC7Kh8l4g', 'BVf-pipXhN8', 'iSEvfuJO0hQ']
# KBS K-Choreo uploads in no earlier manifest.
NEW_KCHOREO = ['0CERqxxRtfk', '1XKFyoQHFbw', 'Qqzzn4q-MXg', 'aRhvMfO5EGI', 'bQ3IxbavILA', 'gwQ_nVqzedA', 'sTuJTpPBCYU',
               '8szlB4fjWBc', 'CxBgUV71B0Q', 'nU9CtFcDDQ4', 'UiM-7hda8pE', 'c2S1Oe7e3bg', 'cGSGHtdG09A', 'ny5foKuN0c0',
               'pDFJNlFqwDQ', 'v3dMW3QIXdo', '5KtYS8b5AAU', '9rmtaiUXvUU', 'JOiFVbOzC_k', 'NmIj632F9V0', 'oKLGob5kZDY',
               '49MmLMbHMLc', '6eUozk4LH0U', 'S05vF2gMZaQ', '_ctSy8xDjmI', 'eV2PSUE-UPY']
# The same performance uploaded twice: member -> group key (the smallest ID).
SAME_PERFORMANCE = {'nU9CtFcDDQ4': 'CxBgUV71B0Q'}
# Other uploaders, split by uploader so Test holds uploaders no other split has.
FANCAM = {'tune': ['NGexPyAJgMA', '1XBSMop4F4E', '2yChdcmnMjI'],          # Zoe Getaway
          'validation': ['h4ItEqfGPzY', 'pizkYMJhaWA', 'On3ZB7DhJrA'],   # Blackpink in the front row
          'test': ['VZqfV5rxAeo', 'VugwJA010VQ', 'lvwkky0EfQU']}         # GREATDESTINATION, Jumeng
SEALED = {'rTyxh15BCsw', 'LdlEgjn61AE'}        # Frozen IDs of open-content v2: never opened
LEFT_OUT = {'tHd-f13W7v8', 'd5ulLm1dv-Q'}      # PQ rendition; incomplete SDR without info JSON

FRACTIONS = (0.20, 0.40, 0.70)
FOLDERS = ['data_video/4K'] + [f'data_video/HDR_SDR_pairs_4K_{n}' for n in range(2, 8)]
FIRST_STUDY = 'data_video/kchoreo-4k'
OUTPUT = 'data_video/youtube-4k-v2'


def repo_root():
    return os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..'))


def split_table():
    """Upload -> 'tune' | 'validation' | 'test'."""
    table = {}

    def put(video, split):
        assert video not in table, f'{video} is assigned twice'
        table[video] = split

    for video in TUNE_FIRST + SPENT_TEST_TO_TUNE + INHERITED_TUNE:
        put(video, 'tune')
    for video in VALIDATION_FIRST + SPENT_TEST_TO_VALIDATION + INHERITED_VALIDATION:
        put(video, 'validation')
    # New K-Choreo: performance groups sorted by key, index mod 5: 0, 1 -> tune; 2 -> validation; 3, 4 -> test.
    groups = {}
    for video in NEW_KCHOREO:
        groups.setdefault(SAME_PERFORMANCE.get(video, video), []).append(video)
    assert all(key == min(members) for key, members in groups.items()), 'a group key is its smallest ID'
    for index, key in enumerate(sorted(groups)):
        for video in groups[key]:
            put(video, ('tune', 'tune', 'validation', 'test', 'test')[index % 5])
    for split, videos in FANCAM.items():
        for video in videos:
            put(video, split)
    assert not (set(table) & (SEALED | LEFT_OUT)), 'a sealed or left-out upload is in the table'
    return table


def _copies(root, video, role):
    """(folder, total bytes, input) of each copy of one rendition, in FOLDERS order."""
    found = []
    for folder in FOLDERS:
        directory = f'{root}/{folder}/{video}'
        if not os.path.isdir(directory):
            continue
        parts = sorted(p for p in os.listdir(directory) if p.startswith(f'{role}.webm.part'))
        if parts:
            paths = [f'{directory}/{p}' for p in parts]
            found.append((folder, sum(os.path.getsize(p) for p in paths), 'concat:' + '|'.join(paths)))
        elif os.path.exists(f'{directory}/{role}.webm'):
            found.append((folder, os.path.getsize(f'{directory}/{role}.webm'), f'{directory}/{role}.webm'))
    return found


def source(root, video, role):
    """ffmpeg input of one rendition ('hdr' or 'sdr'): the latest folder whose copy is complete. A copy is
    complete when its SDR and its HDR are each at least 90% of the largest copy of that rendition."""
    if video in SEALED or video in LEFT_OUT:
        raise SystemExit(f'{video} is sealed or left out; it is never opened')
    copies = {r: _copies(root, video, r) for r in ('hdr', 'sdr')}
    largest = {r: max((size for _, size, _ in copies[r]), default=0) for r in copies}
    complete = [folder for folder in FOLDERS
                if all(any(f == folder and size >= 0.9 * largest[r] for f, size, _ in copies[r]) for r in copies)]
    if not complete:
        raise SystemExit(f'no complete copy of {video}')
    return next(path for folder, _, path in copies[role] if folder == complete[-1])


def _sh(*arguments):
    return subprocess.check_output(arguments).decode()


def _keyframes(path):
    out = _sh('ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'packet=pts_time,flags',
              '-of', 'csv=p=0', path)
    return sorted({round(float(t), 3) for t, flags in (line.split(',')[:2] for line in out.split() if ',' in line)
                   if 'K' in flags and t != 'N/A'})


def _info(root, video):
    for folder in reversed(FOLDERS):
        try:
            return json.load(open(f'{root}/{folder}/{video}/hdr.info.json'))
        except Exception:
            continue
    return {}


def _cut(root, video, split):
    hdr, sdr = source(root, video, 'hdr'), source(root, video, 'sdr')
    info = _info(root, video)
    uploader = info.get('channel') or info.get('uploader') or ''
    duration = float(_sh('ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', hdr).strip())
    hdr_keys, sdr_keys = _keyframes(hdr), _keyframes(sdr)
    os.makedirs(f'{root}/{OUTPUT}/{video}', exist_ok=True)
    pairs = []
    for fraction in FRACTIONS:
        target = duration * fraction
        options = [(min(abs(s - h) for s in sdr_keys), -h, h) for h in hdr_keys if target - 30 <= h <= target]
        assert options, (video, fraction)
        gap, _, h = min(options)
        assert gap <= 1.5, (video, fraction, gap)
        s = min(sdr_keys, key=lambda k: (abs(k - h), -k))
        tag = f'w{int(round(fraction * 100)):02d}'
        files = {}
        for role, path, start in (('hdr', hdr, h), ('sdr', sdr, s)):
            output = f'{root}/{OUTPUT}/{video}/{video}_{role}_{tag}_10s.mp4'
            if not os.path.exists(output):
                partial = output + '.partial.mp4'
                subprocess.check_call(['ffmpeg', '-hide_banner', '-nostdin', '-loglevel', 'error', '-y', '-ss', str(start),
                                       '-i', path, '-map', '0:v:0', '-c', 'copy', '-t', '10',
                                       '-avoid_negative_ts', 'make_zero', '-bsf:v', 'setts=ts=TS-STARTPTS',
                                       '-movflags', '+faststart', partial])
                os.replace(partial, output)
            started = _sh('ffprobe', '-v', 'error', '-show_entries', 'format=start_time', '-of', 'csv=p=0', output).strip()
            assert abs(float(started)) < 1e-6, (output, started)
            files[role] = f'{video}/{os.path.basename(output)}'
        pairs.append({'id': f'y4k_{video}_{tag}', 'video': video, 'split': split,
                      'contentFamily': 'K-Choreo' if uploader == 'KBS Kpop' else 'YouTube HLG fancam',
                      'sdr': files['sdr'], 'hdr': files['hdr'], 'uploader': uploader,
                      'hdrStartSeconds': h, 'sdrStartSeconds': s, 'sdrMinusHDRStartSeconds': round(s - h, 3),
                      'durationSeconds': 10, 'sourceDurationSeconds': duration, 'title': info.get('title', ''),
                      'sourceURL': f'https://www.youtube.com/watch?v={video}'})
        print(pairs[-1]['id'], split, h, s, flush=True)
    return pairs


def main():
    root = sys.argv[1]
    table = split_table()
    if '--check' in sys.argv[2:]:
        for split in ('tune', 'validation', 'test'):
            videos = sorted(v for v, s in table.items() if s == split)
            print(split, len(videos), ' '.join(videos))
        return
    first = {}
    for pair in json.load(open(f'{root}/{FIRST_STUDY}/manifest.json'))['pairs']:
        first.setdefault(pair['video'], []).append(pair)
    pairs = []
    for video in sorted(table):
        if video in first:
            for pair in first[video]:
                pairs.append(dict(pair, split=table[video], uploader='KBS Kpop',
                                  sdr='../kchoreo-4k/' + pair['sdr'], hdr='../kchoreo-4k/' + pair['hdr']))
        else:
            pairs.extend(_cut(root, video, table[video]))
    by_video = {}
    for pair in pairs:
        by_video.setdefault(pair['video'], set()).add(pair['split'])
    assert all(len(splits) == 1 for splits in by_video.values()) and set(by_video) == set(table)
    os.makedirs(f'{root}/{OUTPUT}', exist_ok=True)
    json.dump({'version': 2, 'note': 'YouTube 4K preset study v2: VP9.2 HLG rendition and the automatic BT.709 SDR '
               'rendition of the same upload. Split by upload; see dataset/acquisition/youtube-4k-v2/cut_windows.py.',
               'pairs': pairs}, open(f'{root}/{OUTPUT}/manifest.json', 'w'), indent=2, ensure_ascii=False)
    print(len(pairs), 'pairs')


if __name__ == '__main__':
    main()
