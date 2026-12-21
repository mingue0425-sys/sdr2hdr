"""Writes data_video/youtube-4k-v10/manifest.json: the Tune and Validation of the calibrated-v10-youtube study
(docs/superpowers/specs/2026-11-16-calibrated-v10-youtube-design.md, "Data hygiene"), from
data_video/youtube-4k-v3/manifest.json and the pair-quality record dataset/analysis/v10-pair-quality-v1.json.
Reads those two JSON files only; opens no media.

- Every v3 Tune and Validation pair is kept, with its split and every field, unless its upload's pair-quality verdict
  (splits.<split>.uploads[video].verdict) is 'fail': then every window of that upload is left out and the upload is
  listed in excludedByPairQuality ({video: value}). Unchecked uploads are kept. Windows the aligner rejects are kept
  (the study rejects them again).
- No Test pairs: v3's Test is spent, and the v10 Test is data_video/youtube-v10-sections/.
- Media paths are rebased from data_video/youtube-4k-v3/ to data_video/youtube-4k-v10/, so each resolves to the same
  file: normpath(join(v10dir, path)) == normpath(join(v3dir, v3path)).
- pairQualitySHA256 is the SHA-256 of the record's bytes. The record must hold Tune and Validation sections whose
  uploads are exactly v3's Tune and Validation uploads.

Usage: python3 -I -B build_manifest.py REPO_ROOT
"""
import hashlib
import json
import os
import posixpath
import sys

sys.dont_write_bytecode = True

V3_DIR = 'data_video/youtube-4k-v3'
OUTPUT = 'data_video/youtube-4k-v10'
PAIR_QUALITY = 'dataset/analysis/v10-pair-quality-v1.json'
SPLITS = ('tune', 'validation')


def rebase(path):
    """A v3 media path (relative to V3_DIR), relative to OUTPUT."""
    return posixpath.relpath(posixpath.normpath(posixpath.join(V3_DIR, path)), OUTPUT)


def filtered(v3, record):
    """The v10 Tune/Validation manifest (without pairQualitySHA256) from the v3 manifest and the pair-quality record."""
    splits = record.get('splits', {})
    missing = [s for s in SPLITS if s not in splits]
    if missing:
        raise SystemExit(f'the pair-quality record has no {missing} section: run v10_pair_quality.py windows first')
    excluded = {}
    for split in SPLITS:
        uploads = splits[split]['uploads']
        v3_uploads = {p['video'] for p in v3['pairs'] if p['split'] == split}
        if v3_uploads != set(uploads):
            raise SystemExit(f'the pair-quality record is of other {split} uploads: only in v3 '
                             f'{sorted(v3_uploads - set(uploads))}, only in the record {sorted(set(uploads) - v3_uploads)}')
        excluded.update({v: uploads[v]['value'] for v in sorted(uploads) if uploads[v]['verdict'] == 'fail'})
    pairs = []
    for pair in v3['pairs']:
        if pair['split'] in SPLITS and pair['video'] not in excluded:
            pairs.append(dict(pair, sdr=rebase(pair['sdr']), hdr=rebase(pair['hdr'])))
    return {'version': 10,
            'note': 'YouTube 4K preset study v10 (calibrated-v10-youtube), Tune and Validation: the youtube-4k-v3 Tune '
                    'and Validation pairs (media in place, paths rebased) less every window of the uploads that failed '
                    'pair quality (dataset/analysis/v10-pair-quality-v1.json). No Test pairs. See '
                    'dataset/acquisition/youtube-4k-v10/build_manifest.py.',
            'excludedByPairQuality': dict(sorted(excluded.items())),
            'pairs': pairs}


def build(root, record_path=None):
    record_path = record_path or os.path.join(root, PAIR_QUALITY)
    with open(os.path.join(root, V3_DIR, 'manifest.json')) as f:
        v3 = json.load(f)
    with open(record_path, 'rb') as f:
        raw = f.read()
    manifest = filtered(v3, json.loads(raw))
    manifest = {'version': manifest['version'], 'note': manifest['note'],
                'pairQualitySHA256': hashlib.sha256(raw).hexdigest(),
                'excludedByPairQuality': manifest['excludedByPairQuality'], 'pairs': manifest['pairs']}
    os.makedirs(os.path.join(root, OUTPUT), exist_ok=True)
    with open(os.path.join(root, OUTPUT, 'manifest.json'), 'w') as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
    for split in SPLITS:
        kept = [p for p in manifest['pairs'] if p['split'] == split]
        print(split, len(kept), 'pairs,', len({p['video'] for p in kept}), 'uploads')
    print('left out by pair quality:', manifest['excludedByPairQuality'])
    return manifest


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    build(os.path.abspath(sys.argv[1]))


if __name__ == '__main__':
    main()
