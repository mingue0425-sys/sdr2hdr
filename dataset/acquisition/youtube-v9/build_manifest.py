"""Writes data_video/youtube-v9-sections/manifest.json: the v9 one-shot Test (every cut window of the fetched uploads,
split "test"), from the record.json each upload's fetch left (fetch_sections.py). Opens no media.

The uploads must be new: none may be sealed or appear in any earlier study manifest (youtube-4k-v2, youtube-4k-v3,
kchoreo-4k), so nothing fitted, searched or tested before has seen them.

Usage: python3 -I build_manifest.py REPO_ROOT
"""
import glob
import json
import os
import sys

OUTPUT = 'data_video/youtube-v9-sections'
EARLIER = ['data_video/youtube-4k-v2/manifest.json', 'data_video/youtube-4k-v3/manifest.json',
           'data_video/kchoreo-4k/manifest.json']
SEALED = {'rTyxh15BCsw', 'LdlEgjn61AE'}


def content_family(channel):
    """v3's rule (dataset/acquisition/youtube-4k-v3/cut_windows.py)."""
    return 'K-Choreo' if channel in ('KBS Kpop', 'KBS WORLD TV') else 'YouTube HLG fancam'


def pairs(records, spent=frozenset()):
    out = []
    for record in sorted(records, key=lambda r: r['video']):
        video = record['video']
        if video in SEALED or video in spent:
            raise SystemExit(f'{video} is sealed or already used by an earlier study')
        for window in record['windows']:
            if 'skipped' in window:
                continue
            out.append({
                'id': f"v9_{video}_{window['tag']}", 'video': video, 'split': 'test',
                'contentFamily': content_family(record['channel']),
                'sdr': f"{video}/{window['files']['sdr']}", 'hdr': f"{video}/{window['files']['hdr']}",
                'uploader': record['channel'], 'hdrStartSeconds': window['hdrStartSeconds'],
                'sdrStartSeconds': window['sdrStartSeconds'],
                'sdrMinusHDRStartSeconds': window['sdrMinusHDRStartSeconds'], 'durationSeconds': 10,
                'sourceDurationSeconds': record['durationSeconds'], 'title': record['title'],
                'sourceURL': record['sourceURL']})
    return out


def earlier_videos(root):
    videos = set()
    for path in EARLIER:
        try:
            videos |= {p['video'] for p in json.load(open(f'{root}/{path}'))['pairs'] if 'video' in p}
        except FileNotFoundError:
            continue
    return videos


def main():
    root = sys.argv[1]
    records = [json.load(open(f)) for f in sorted(glob.glob(f'{root}/{OUTPUT}/*/record.json'))]
    result = pairs(records, spent=earlier_videos(root))
    json.dump({'version': 9, 'note': 'v9 one-shot Test: VP9.2 HLG rendition and the automatic SDR rendition of 4K '
               'YouTube uploads no earlier study read, cut as section downloads (dataset/acquisition/youtube-v9/).',
               'pairs': result}, open(f'{root}/{OUTPUT}/manifest.json', 'w'), indent=2, ensure_ascii=False)
    print(len(records), 'uploads,', len(result), 'pairs')


if __name__ == '__main__':
    main()
