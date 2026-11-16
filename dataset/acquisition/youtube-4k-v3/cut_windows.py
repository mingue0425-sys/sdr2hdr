"""Writes data_video/youtube-4k-v3/manifest.json for the calibrated-v8-youtube preset study
(docs/superpowers/specs/2026-11-15-calibrated-v8-youtube-design.md).

- Tune and Validation keep every youtube-4k-v2 pair and its split; their window files are reused in place
  (paths rebased to ../youtube-4k-v2/, or left at ../kchoreo-4k/).
- v2's Test (read once, for v7) is spent: it is in no split, so its uploaders stay unseen in Tune and Validation.
- New uploads from HDR_SDR_pairs_4K_8 and _9 are cut with v2's rule (dataset/acquisition/youtube-4k-v2/cut_windows.py:
  three 10 s windows at 20/40/70%, keyframe-aligned stream copy, no decode) into data_video/youtube-4k-v3/<video>/.
- Transfer: yt-dlp labels every upload "HDR10"; a header-only ffprobe of the HDR rendition of all 25 new uploads
  (2026-11-15) reported arib-std-b67 (HLG), BT.2020, for every one. Nothing here probes the transfer again.
- Only ffprobe and stream copy touch a Test upload here. Sealed IDs are never opened.

Usage: python3 -I cut_windows.py REPO_ROOT [--check]     (--check prints the split table and opens no media)
"""
import importlib.util
import json
import os
import sys

_here = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location('cut_windows_v2', os.path.join(_here, '..', 'youtube-4k-v2', 'cut_windows.py'))
v2 = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(v2)

V2_MANIFEST = 'data_video/youtube-4k-v2/manifest.json'
OUTPUT = 'data_video/youtube-4k-v3'
FOLDERS = ['data_video/4K'] + [f'data_video/HDR_SDR_pairs_4K_{n}' for n in range(2, 10)]
SEALED = v2.SEALED
LEFT_OUT = {'tHd-f13W7v8',     # PQ rendition (v2)
            'OU56KwZcua4'}     # incomplete, no info JSON
# v2's Test, read once for v7: in no split.
V2_SPENT_TEST = ['5KtYS8b5AAU', '6eUozk4LH0U', 'JOiFVbOzC_k', 'NmIj632F9V0', '_ctSy8xDjmI', 'aRhvMfO5EGI',
                 'eV2PSUE-UPY', 'gwQ_nVqzedA', 'sTuJTpPBCYU', 'v3dMW3QIXdo', 'VZqfV5rxAeo', 'VugwJA010VQ', 'lvwkky0EfQU']
# zWpnFNYlggE: open-content-v2 Tune ID (v7's rule). Zoe Getaway (a Tune uploader): xikers TRICKY HOUSE PARIS 240210 x3
# and iKON PARIS 230701, events already in Tune, and IVE PARIS 20240604.
NEW_TUNE = ['zWpnFNYlggE', 'Ozi4u1URmYY', '7QXvVPpMtAU', 'QIVkHVAEoXA', 'j99uPnmEtXo', '5nlao6CYwNg']
NEW_VALIDATION = ['d7s-2eLvT8Q']     # open-content-v2 Validation ID
TEST = ['bMVOt5m4o8Y', 'fZlFWII-JIg', 'uK_UAHweMKM', 'wcPo6Soc_CU', 'xQqRuXfHSi4', '4Oxzk7ZGIgg', '4_pO7cFrjIU',
        'JGWnkgYp6i8', 'MyFPgkab6f4', 'RG1TR2GGNhw', 'VxcR-tQeMYE',            # KBS Kpop
        '71gQnCBeHmo', 'J-5ql1VkYz4', 'd5ulLm1dv-Q', 'DWXnLOQXnwo', 'qCT6jd4VOrc',  # GREATDESTINATION
        '8PPWgz6NE2A',                                                           # ITZYMIDZY
        'pEFzfapXrsY']                                                           # KBS WORLD TV (VP9 rendition is HLG)

# v2's cutting functions read these module globals.
v2.FOLDERS, v2.LEFT_OUT, v2.OUTPUT = FOLDERS, LEFT_OUT, OUTPUT
source = v2.source
repo_root = v2.repo_root


def content_family(uploader):
    return 'K-Choreo' if uploader in ('KBS Kpop', 'KBS WORLD TV') else 'YouTube HLG fancam'


def v2_splits(root):
    splits = {}
    for pair in json.load(open(f'{root}/{V2_MANIFEST}'))['pairs']:
        splits[pair['video']] = pair['split']
    return splits


def split_table(previous):
    """Upload -> split. `previous` is youtube-4k-v2's upload -> split."""
    table = {}

    def put(video, split):
        assert video not in table, f'{video} is assigned twice'
        table[video] = split

    for video, split in previous.items():
        if split != 'test' and video not in V2_SPENT_TEST:
            put(video, split)
    for video in NEW_TUNE:
        put(video, 'tune')
    for video in NEW_VALIDATION:
        put(video, 'validation')
    for video in TEST:
        put(video, 'test')
    assert not (set(table) & (SEALED | LEFT_OUT | set(V2_SPENT_TEST))), 'a sealed, left-out or spent upload is in the table'
    return table


def rebase(pair):
    """A v2 pair's media paths, relative to data_video/youtube-4k-v3/."""
    moved = dict(pair)
    for role in ('sdr', 'hdr'):
        if not moved[role].startswith('../'):
            moved[role] = '../youtube-4k-v2/' + moved[role]
    return moved


def main():
    root = sys.argv[1]
    previous = v2_splits(root)
    table = split_table(previous)
    if '--check' in sys.argv[2:]:
        for split in ('tune', 'validation', 'test'):
            videos = sorted(v for v, s in table.items() if s == split)
            print(split, len(videos), ' '.join(videos))
        return
    pairs = [rebase(p) for p in json.load(open(f'{root}/{V2_MANIFEST}'))['pairs'] if p['video'] in table]
    for video in sorted(v for v in table if v not in previous):
        for pair in v2._cut(root, video, table[video]):
            pair['contentFamily'] = content_family(pair['uploader'])
            pairs.append(pair)
    by_video = {}
    for pair in pairs:
        by_video.setdefault(pair['video'], set()).add(pair['split'])
    assert all(len(splits) == 1 for splits in by_video.values()) and set(by_video) == set(table)
    json.dump({'version': 3, 'note': 'YouTube 4K preset study v3 (calibrated-v8-youtube): VP9.2 HLG rendition and the '
               'automatic BT.709 SDR rendition of the same upload. Split by upload; see '
               'dataset/acquisition/youtube-4k-v3/cut_windows.py.',
               'pairs': pairs}, open(f'{root}/{OUTPUT}/manifest.json', 'w'), indent=2, ensure_ascii=False)
    print(len(pairs), 'pairs')


if __name__ == '__main__':
    main()
