"""Finds candidate uploads for the v10 one-shot Test from YouTube metadata only. Downloads no media.

Steps (each a subcommand; results are cached under .build/tmp/v10-candidates/, so a re-run sends no repeat request):
- search: flat listings (`ytsearchN:` queries and channel /videos pages) -> id, title, channel, duration.
- pool: drops every upload the project has used or listed (see `excluded`), and anything under 90 s.
- probe ID ...: `yt-dlp -J --skip-download` per upload, one at a time, PAUSE seconds apart. Stops at the first
  bot check. Only the format table is kept (no stream URLs).
- assemble SELECTION.json: writes dataset/acquisition/youtube-v10/candidates.json.

yt-dlp runs with --ignore-config --no-cache-dir, no cookies, no login, the default user agent; TMPDIR, DENO_DIR and
XDG_CACHE_HOME point into .build/tmp/v10-candidates/.

Recognition (v9's rule, dataset/acquisition/youtube-v9/fetch_sections.py):
- HDR: format 337 (VP9 profile 2, 2160p). yt-dlp labels every HDR format "HDR10"; the transfer is read from the
  full codec strings YouTube gives for the same upload's other HDR formats (vp09.02.*.*.*.*.TT / av01.*....TT):
  18 = HLG (arib-std-b67), 16 = PQ. A candidate needs 18 and no 16.
- SDR: YouTube's own VP9 SDR rendition of the same upload, 315 (2160p60), else 313 (2160p).
- Size: three 18 s sections of each rendition, 54 s x (HDR + SDR average bitrate).

Exclusion: build_manifest.py's own logic (SEALED, earlier_videos()) over its manifests plus the v9 Test manifest;
then every id in the earlier plans and lists, the study folder names, the raw download folders (youtube-4k-v3's
FOLDERS list, tested by an os.path.isdir per candidate id here, the same test v2's _copies starts with; the folders
are never listed and nothing in them is opened), and a literal search of the repository's text files.

The chosen 18 and the spares, with notes, are in selection.json next to this script.

Usage: python3 -I -B find_candidates.py REPO_ROOT {search|pool|probe ID ...|assemble selection.json}
"""
import datetime
import glob
import importlib.util
import json
import os
import re
import subprocess
import sys
import time

YT_DLP = '/opt/homebrew/bin/yt-dlp'
WORK = '.build/tmp/v10-candidates'
OUT = 'dataset/acquisition/youtube-v10/candidates.json'
PAUSE = 8
MIN_DURATION = 90
SECTIONS, SECTION_SECONDS = 3, 18
BOT_CHECK = ('not a bot', 'Sign in to confirm', 'confirm you')

QUERIES = [
    'ytsearch40:4K HDR fancam kpop',
    'ytsearch40:4K60 HDR fancam',
    'ytsearch40:직캠 4K HDR',
    'ytsearch40:4K 60P HDR 직캠',
    'ytsearch40:HLG 직캠',
    'ytsearch40:kpop concert fancam 4K HDR world tour',
    'ytsearch40:VIP fancam 4K60 HDR',
    'ytsearch30:뮤뱅 원테이크 4K HDR',
    'ytsearch30:K-Choreo 8K HDR',
    'ytsearch30:4K HDR festival kpop stage fancam 2026',
]
# Channel /videos listings: the other Tune channel, and two new channels searched for replacements.
CHANNELS = ['@ZoeGetaway', 'channel/UCdYF4GdX0q1j6er-A6Nbobw', 'channel/UChUo3_dRfvJp7FsoLnMkICQ']

EXTRA_MANIFESTS = ['data_video/youtube-v9-sections/manifest.json']
PLANS = ['dataset/acquisition/youtube-v9/plan.json', 'dataset/acquisition/open-content-v2/youtube-hlg-plan-v1.json']
STUDY_FOLDERS = ['data_video/kchoreo-v2', 'data_video/youtube-hlg', 'data_video/kchoreo-4k', 'data_video/youtube-4k-v2',
                 'data_video/youtube-4k-v3', 'data_video/youtube-v9-sections']
# Text files outside data_video, searched recursively (rg, text types only); data_video JSON files named explicitly.
TEXT_GLOBS = ['*.json', '*.md', '*.py', '*.sh', '*.swift', '*.txt', '*.csv', '*.yaml', '*.yml', '*.tsv']
DATA_JSON = ['data_video/*.json', 'data_video/open-content/*.json', 'data_video/open-content-v2/*.json',
             'data_video/real_media/*.json', 'data_video/visual-regression/*.json', 'data_video/kchoreo-4k/*.json',
             'data_video/youtube-4k-v2/*.json', 'data_video/youtube-4k-v3/*.json',
             'data_video/youtube-v9-sections/*.json']
ID = re.compile(r'^[A-Za-z0-9_-]{11}$')


def _load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def env(root):
    work = f'{root}/{WORK}'
    for sub in ('tmp', 'deno', 'xdg', 'probes', 'listings'):
        os.makedirs(f'{work}/{sub}', exist_ok=True)
    return dict(os.environ, TMPDIR=f'{work}/tmp/', DENO_DIR=f'{work}/deno', XDG_CACHE_HOME=f'{work}/xdg')


def yt_dlp(root, *args):
    """Metadata only: every call carries -J/--flat-playlist and --skip-download."""
    assert '--skip-download' in args and ('-J' in args or '--dump-json' in args)
    return subprocess.run([YT_DLP, '--ignore-config', '--no-cache-dir', '--no-warnings', *args],
                          capture_output=True, text=True, env=env(root), cwd=f'{root}/{WORK}')


def bot_checked(stderr):
    return any(b in stderr for b in BOT_CHECK)


# ---------------------------------------------------------------- exclusion

def excluded(root):
    """id -> first source that names it."""
    bm = _load(f'{root}/dataset/acquisition/youtube-v9/build_manifest.py', 'build_manifest_v9')
    out = {v: 'build_manifest.SEALED' for v in bm.SEALED}
    for v in bm.earlier_videos(root):
        out.setdefault(v, 'build_manifest.earlier_videos (v2, v3, kchoreo-4k manifests)')
    bm.EARLIER = list(EXTRA_MANIFESTS)
    for v in bm.earlier_videos(root):
        out.setdefault(v, 'youtube-v9-sections manifest (via build_manifest.earlier_videos)')
    for path in PLANS:
        data = json.load(open(f'{root}/{path}'))
        entries = data if isinstance(data, list) else [e for k in ('main', 'general') for e in data.get(k, [])]
        for e in entries:
            out.setdefault(e['id'], path)
    for folder in STUDY_FOLDERS:
        for name in os.listdir(f'{root}/{folder}'):
            if ID.match(name):
                out.setdefault(name, folder + '/ (folder name)')
    return out


def raw_folder_hits(root, videos):
    """youtube-4k-v3's FOLDERS (data_video/4K, HDR_SDR_pairs_4K_2.._9): an os.path.isdir per id (the test v2's
    _copies starts with). Nothing is listed or opened."""
    v3 = _load(f'{root}/dataset/acquisition/youtube-4k-v3/cut_windows.py', 'cut_windows_v3')
    hits = {}
    for video in videos:
        for folder in v3.FOLDERS:
            if os.path.isdir(f'{root}/{folder}/{video}'):     # the test v2._copies starts with
                hits[video] = folder
                break
    return hits


def text_hits(root, videos):
    """Literal search for each id in the repository's text files (outside .build, the raw folders and youtube-v10)."""
    if not videos:
        return {}
    ids_file = f'{root}/{WORK}/ids.txt'
    open(ids_file, 'w').write('\n'.join(sorted(videos)) + '\n')
    globs = [a for g in TEXT_GLOBS for a in ('-g', g)]
    skip = ['-g', '!.build/**', '-g', '!data_video/**', '-g', '!dataset/acquisition/youtube-v10/**', '-g', '!.git/**']
    data_files = [os.path.relpath(f, root) for pattern in DATA_JSON for f in sorted(glob.glob(f'{root}/{pattern}'))]
    hits = {}
    for args in ([*globs, *skip, '.'], data_files):
        out = subprocess.run(['rg', '--no-ignore', '-o', '-F', '-f', ids_file, '--no-heading', '-H', *args],
                             capture_output=True, text=True, cwd=root).stdout
        for line in out.splitlines():
            path, _, token = line.rpartition(':')
            if token in videos:
                hits.setdefault(token, path.split(':')[0])
    return hits


# ---------------------------------------------------------------- search, pool, probe

def search(root, extra):
    for query in QUERIES + [f'https://www.youtube.com/{c}/videos' for c in CHANNELS] + extra:
        name = re.sub(r'[^0-9A-Za-z가-힣]+', '_', query)[:80]
        path = f'{root}/{WORK}/listings/{name}.json'
        if os.path.exists(path):
            continue
        done = yt_dlp(root, '--flat-playlist', '-J', '--skip-download', '--playlist-end', '60', '--', query)
        if done.returncode:
            print('listing failed:', query, done.stderr.strip().splitlines()[-1:], flush=True)
            if bot_checked(done.stderr):
                raise SystemExit('bot check: stopped')
            continue
        entries = [{'id': e.get('id'), 'title': e.get('title'), 'channel': e.get('channel') or e.get('uploader'),
                    'duration': e.get('duration'), 'query': query}
                   for e in json.loads(done.stdout).get('entries') or [] if e.get('id')]
        json.dump(entries, open(path, 'w'), indent=1, ensure_ascii=False)
        print(len(entries), query, flush=True)
        time.sleep(PAUSE)


def listings(root):
    rows = {}
    folder = f'{root}/{WORK}/listings'
    for name in sorted(os.listdir(folder)):
        for e in json.load(open(f'{folder}/{name}')):
            rows.setdefault(e['id'], e)
    return rows


def pool(root):
    rows = listings(root)
    used = excluded(root)
    raw = raw_folder_hits(root, set(rows))
    text = text_hits(root, set(rows))
    kept = []
    for vid, e in rows.items():
        reason = used.get(vid) or (raw.get(vid) and 'raw download folder') or text.get(vid)
        if reason:
            print('excluded', vid, reason, flush=True)
            continue
        if (e.get('duration') or 0) < MIN_DURATION:
            continue
        kept.append(e)
    json.dump(kept, open(f'{root}/{WORK}/pool.json', 'w'), indent=1, ensure_ascii=False)
    for e in kept:
        print(e['id'], e.get('duration'), '|', e.get('channel'), '|', e.get('title'))
    print(len(rows), 'listed,', len(kept), 'in the pool')


def transfer(codec):
    parts = (codec or '').split('.')
    if parts[0] == 'vp09' and len(parts) >= 7 and parts[1] == '02':
        return parts[6]
    if parts[0] == 'av01' and len(parts) >= 8:
        return parts[7]
    return None


def reduce(meta):
    keep = ('format_id', 'vcodec', 'width', 'height', 'fps', 'dynamic_range', 'tbr', 'vbr', 'filesize',
            'filesize_approx', 'protocol')
    formats = [{k: f.get(k) for k in keep} for f in meta.get('formats', [])
               if f.get('vcodec') not in (None, 'none') and max(f.get('width') or 0, f.get('height') or 0) >= 3840]
    return {'id': meta.get('id'), 'title': meta.get('title'), 'channel': meta.get('channel'),
            'channelId': meta.get('channel_id'), 'uploadDate': meta.get('upload_date'),
            'duration': meta.get('duration'), 'liveStatus': meta.get('live_status'), 'formats': formats}


def judge(record):
    """(hdr, sdr, hlg evidence, problem) from a reduced probe."""
    by_id = {f['format_id']: f for f in record['formats']}
    transfers = sorted({t for f in record['formats'] if (t := transfer(f['vcodec']))})
    hdr = by_id.get('337')
    sdr = by_id.get('315') or by_id.get('313')
    problem = None
    if not hdr or hdr['vcodec'] not in ('vp9.2',) and not str(hdr['vcodec']).startswith('vp09.02'):
        problem = 'no 337 VP9.2 2160p HDR format'
    elif '16' in transfers:
        problem = 'PQ transfer (16) among HDR formats'
    elif '18' not in transfers:
        problem = 'HLG transfer not shown by any codec string'
    elif not sdr:
        problem = 'no 315/313 VP9 SDR 2160p format'
    elif (record.get('duration') or 0) < MIN_DURATION:
        problem = 'shorter than 90 s'
    return hdr, sdr, transfers, problem


def probe(root, videos):
    for n, video in enumerate(videos):
        path = f'{root}/{WORK}/probes/{video}.json'
        if os.path.exists(path):
            continue
        if n:
            time.sleep(PAUSE)
        done = yt_dlp(root, '-J', '--skip-download', '--', f'https://www.youtube.com/watch?v={video}')
        if done.returncode:
            message = (done.stderr.strip().splitlines() or ['yt-dlp failed'])[-1]
            print(video, 'failed:', message, flush=True)
            if bot_checked(done.stderr):
                raise SystemExit('bot check: stopped')
            json.dump({'id': video, 'error': message}, open(path, 'w'))
            continue
        record = reduce(json.loads(done.stdout))
        json.dump(record, open(path, 'w'), indent=1, ensure_ascii=False)
        hdr, sdr, transfers, problem = judge(record)
        print(video, record['duration'], record['uploadDate'], transfers, problem or 'OK', '|', record['channel'], '|',
              record['title'], flush=True)


# ---------------------------------------------------------------- assemble

def size_mb(hdr, sdr):
    return round(SECTIONS * SECTION_SECONDS * ((hdr['tbr'] or 0) + (sdr['tbr'] or 0)) / 8 / 1000, 1)


def fmt(f):
    return {'formatId': f['format_id'], 'codec': f['vcodec'], 'resolution': f"{f['width']}x{f['height']}",
            'fps': f['fps'], 'bitrateKbps': round(f['tbr'] or 0)}


def assemble(root, selection_path):
    """SELECTION.json: {"recommended": [{"id", "kind", "notes"}...], "spares": [...], "tuneChannels": [...],
    "projectChannels": [...]}."""
    sel = json.load(open(selection_path))
    used = excluded(root)
    every = [e['id'] for e in sel['recommended'] + sel['spares']]
    raw = raw_folder_hits(root, set(every))
    text = text_hits(root, set(every))
    rows = []
    for role in ('recommended', 'spares'):
        for item in sel[role]:
            record = json.load(open(f"{root}/{WORK}/probes/{item['id']}.json"))
            hdr, sdr, transfers, problem = judge(record)
            clash = used.get(item['id']) or raw.get(item['id']) or text.get(item['id'])
            assert not problem and not clash, (item['id'], problem, clash)
            channel = record['channel']
            rows.append({
                'id': record['id'], 'role': role, 'url': f"https://www.youtube.com/watch?v={record['id']}",
                'title': record['title'], 'channel': channel, 'uploadDate': record['uploadDate'],
                'durationSeconds': record['duration'], 'kind': item['kind'],
                'channelStatus': ('in v3 Tune' if channel in sel['tuneChannels'] else
                                  'in the project, not in Tune' if channel in sel['projectChannels'] else
                                  'new to the project'),
                'hdr': fmt(hdr), 'sdr': fmt(sdr), 'hdrTransferCodes': transfers,
                'hlgEvidence': [f"{f['format_id']} {f['vcodec']}" for f in record['formats']
                                if transfer(f['vcodec']) == '18'],
                'windowTargetsSeconds': [round(record['duration'] * x, 1) for x in (0.2, 0.4, 0.7)],
                'estimatedSectionsMB': size_mb(hdr, sdr), 'notes': item.get('notes', '')})
    totals = {role: round(sum(r['estimatedSectionsMB'] for r in rows if r['role'] == role), 1)
              for role in ('recommended', 'spares')}
    channels = {}
    for r in rows:
        c = channels.setdefault(r['channel'], {'recommended': 0, 'spares': 0, 'status': r['channelStatus']})
        c[r['role']] += 1
    json.dump({
        'date': datetime.date.today().isoformat(),
        'purpose': 'v10 one-shot Test candidates (K-pop stage). Metadata only; nothing downloaded.',
        'method': __doc__.split('Usage:')[0].strip(),
        'queries': QUERIES, 'channelListings': CHANNELS + sel.get('extraListings', []),
        'exclusionSources': {
            'build_manifest.py logic': ['SEALED', *_load(f'{root}/dataset/acquisition/youtube-v9/build_manifest.py',
                                                          'bm').EARLIER, *EXTRA_MANIFESTS],
            'plans': PLANS, 'studyFolderNames': STUDY_FOLDERS,
            'rawFolders (per-id lookup, not listed)': _load(f'{root}/dataset/acquisition/youtube-4k-v3/cut_windows.py',
                                                             'v3').FOLDERS,
            'textSearch': {'repositoryGlobs': TEXT_GLOBS, 'dataVideoJSON': DATA_JSON}},
        'excludedIdCount': len(used),
        'sizeRule': f'{SECTIONS} sections x {SECTION_SECONDS} s x (HDR + SDR average bitrate), both renditions',
        'estimatedMB': {**totals, 'all': round(sum(totals.values()), 1)},
        'channels': channels, 'mix': sel.get('mix', ''), 'unsure': sel.get('unsure', []),
        'candidates': rows}, open(f'{root}/{OUT}', 'w'), indent=1, ensure_ascii=False)
    print(len(rows), 'candidates;', totals)


def main():
    root, command = os.path.abspath(sys.argv[1]), sys.argv[2]
    if command == 'search':
        search(root, sys.argv[3:])
    elif command == 'pool':
        pool(root)
    elif command == 'probe':
        probe(root, sys.argv[3:])
    elif command == 'assemble':
        assemble(root, sys.argv[3])
    else:
        raise SystemExit(__doc__)


if __name__ == '__main__':
    main()
