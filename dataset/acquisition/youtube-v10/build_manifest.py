"""Writes data_video/youtube-v10-sections/manifest.json: the v10 one-shot Test (every cut window of the fetched uploads
that passed its header checks, split "test"), from the record.json each upload's fetch left (fetch_sections.py) and
the header checks in fetch-record.json. Opens no media.

v9's builder (dataset/acquisition/youtube-v9/build_manifest.py), loaded, not copied: same pair fields and content
family rule. v10 changes: ids start "v10_", version 10, and the uploads must also be new to the v9 Test manifest.
Every upload must be one of candidates.json's 18 recommended.

--pair-quality RECORD (dataset/analysis/v10-pair-quality-v1.json): uploads whose splits.test verdict is 'fail' are left
out and listed in excludedByPairQuality ({video: value}), with pairQualitySHA256 (SHA-256 of the record's bytes). The
record's Test uploads must be exactly the uploads this builder finds. Refuses when test-opened.json is beside the
manifest (the Test is opened).

Usage: python3 -I -B build_manifest.py REPO_ROOT [--pair-quality RECORD]
"""
import glob
import hashlib
import importlib.util
import json
import os
import sys

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
OUTPUT = 'data_video/youtube-v10-sections'
CANDIDATES = 'dataset/acquisition/youtube-v10/candidates.json'
RECORD = 'dataset/acquisition/youtube-v10/fetch-record.json'


def _load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


v9 = _load(os.path.join(HERE, '..', 'youtube-v9', 'build_manifest.py'), 'build_manifest_v9')
v9.OUTPUT = OUTPUT
v9.EARLIER = list(v9.EARLIER) + ['data_video/youtube-v9-sections/manifest.json']


def pairs(records, spent=frozenset(), approved=None, failed=frozenset()):
    """v9's pairs with v10 ids; a window in `failed` ((video, tag) that failed a header check) is left out."""
    if approved is not None:
        stray = sorted(r['video'] for r in records if r['video'] not in approved)
        if stray:
            raise SystemExit(f'not approved (not recommended): {stray}')
    out = []
    for p in v9.pairs(records, spent=spent):
        assert p['id'].startswith('v9_'), p['id']
        p['id'] = 'v10_' + p['id'][len('v9_'):]
        if (p['video'], p['id'].rsplit('_', 1)[1]) not in failed:
            out.append(p)
    return out


def failed_windows(state):
    return {(v, w['tag']) for v, u in state.get('uploads', {}).items() for w in u.get('windows', [])
            if 'skipped' not in w and not w.get('passed')}


def refuse_if_opened(root):
    if os.path.exists(f'{root}/{OUTPUT}/test-opened.json'):
        raise SystemExit(f'{OUTPUT}/test-opened.json exists: the Test is opened; its manifest is not rebuilt')


def exclude_by_pair_quality(result, quality):
    """(kept pairs, {video: value}) without the uploads whose Test pair-quality verdict is 'fail'. The record does not
    pin this manifest's hash, so its Test uploads must be exactly the uploads of `result`."""
    uploads = quality['splits']['test']['uploads']
    built = {p['video'] for p in result}
    if built != set(uploads):
        raise SystemExit(f'the pair-quality record is of other Test uploads: only in the manifest '
                         f'{sorted(built - set(uploads))}, only in the record {sorted(set(uploads) - built)}')
    excluded = {v: uploads[v]['value'] for v in sorted(uploads) if uploads[v]['verdict'] == 'fail'}
    return [p for p in result if p['video'] not in excluded], excluded


def build(root, pair_quality=None):
    refuse_if_opened(root)
    approved = {c['id'] for c in json.load(open(f'{root}/{CANDIDATES}'))['candidates'] if c['role'] == 'recommended'}
    state = json.load(open(f'{root}/{RECORD}'))
    records = [json.load(open(f)) for f in sorted(glob.glob(f'{root}/{OUTPUT}/*/record.json'))]
    unchecked = sorted(r['video'] for r in records if r['video'] not in state['uploads']
                       or 'windows' not in state['uploads'][r['video']])
    if unchecked:
        raise SystemExit(f'no header checks recorded for {unchecked}: run fetch_sections.py --verify-only')
    failed = failed_windows(state)
    result = pairs(records, spent=v9.earlier_videos(root), approved=approved, failed=failed)
    manifest = {'version': 10, 'note': 'v10 one-shot Test: VP9.2 HLG rendition and the automatic SDR rendition of 4K '
                'YouTube uploads no earlier study read, cut as section downloads (dataset/acquisition/youtube-v10/).'}
    excluded = {}
    if pair_quality is not None:
        with open(pair_quality, 'rb') as f:
            raw = f.read()
        result, excluded = exclude_by_pair_quality(result, json.loads(raw))
        manifest['pairQualitySHA256'] = hashlib.sha256(raw).hexdigest()
        manifest['excludedByPairQuality'] = excluded
    manifest['pairs'] = result
    with open(f'{root}/{OUTPUT}/manifest.json', 'w') as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
    print(len(records), 'uploads,', len(result), 'pairs,', len(failed), 'windows left out for failed header checks,',
          len(excluded), 'uploads left out by pair quality', sorted(excluded))
    return manifest


def main():
    args = sys.argv[1:]
    pair_quality = None
    if '--pair-quality' in args:
        i = args.index('--pair-quality')
        pair_quality = args[i + 1]
        del args[i:i + 2]
    if len(args) != 1:
        raise SystemExit(__doc__)
    build(os.path.abspath(args[0]), pair_quality)


if __name__ == '__main__':
    main()
