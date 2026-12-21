"""Fetches the v10 Test windows: the 18 "recommended" uploads of candidates.json (owner-approved 2026-11-16), as
section downloads, by v9's own fetcher (dataset/acquisition/youtube-v9/fetch_sections.py, loaded, not copied).

v9's method, unchanged: per upload, windows at 20/40/70% of the duration; an 18 s stream-copied section of the VP9.2
HLG rendition (337) and of YouTube's SDR rendition (315, else 313, as candidates.json names it); both cut at the same
keyframe with timestamps kept (the fixed cut: the window must start on the chosen keyframe), rebased to 10 s; the
sections are deleted once cut. A window with no usable keyframe is skipped and recorded.

What v10 adds around it:
- only the 18 recommended ids; spares and any other id are refused, as is any sealed id or any upload in an earlier
  study manifest (v2, v3, kchoreo-4k, v9 Test), checked before any request;
- yt-dlp runs with --ignore-config --no-cache-dir, no cookies or login, the default user agent, at least PAUSE s
  apart; TMPDIR, XDG_CACHE_HOME and DENO_DIR point into .build/tmp/v10-fetch/. A bot check or sign-in wall pauses
  BOT_PAUSE s and retries at most BOT_RETRIES times, then stops the whole run;
- free space (df -k) is checked before every upload; below MIN_FREE_KB the run stops;
- the windows are checked from stream/format headers (ffprobe, no frame decoding) and written to fetch-record.json
  next to this script, after every upload.

Only ffprobe headers and stream copy touch the media: these are Test uploads, unseen until v10's one-shot Test.
Signed stream URLs are never written to disk or printed.

Usage: python3 -I -B fetch_sections.py REPO_ROOT [ID ...]      (IDs: a subset of the recommended 18)
       python3 -I -B fetch_sections.py REPO_ROOT --verify-only  (re-check headers of what is on disk; no requests)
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

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
OUTPUT = 'data_video/youtube-v10-sections'
WORK = '.build/tmp/v10-fetch'
CANDIDATES = 'dataset/acquisition/youtube-v10/candidates.json'
RECORD = 'dataset/acquisition/youtube-v10/fetch-record.json'
EARLIER = ['data_video/youtube-4k-v2/manifest.json', 'data_video/youtube-4k-v3/manifest.json',
           'data_video/kchoreo-4k/manifest.json', 'data_video/youtube-v9-sections/manifest.json']
YT_DLP = '/opt/homebrew/bin/yt-dlp'
PAUSE = 8                      # seconds between yt-dlp calls
BOT_PAUSE, BOT_RETRIES = 300, 2
BOT_CHECK = ('not a bot', 'Sign in to confirm', 'confirm you', 'HTTP Error 429')
MIN_FREE_KB = int(2.5 * 1024 * 1024)
DF_VOLUME = '/Volumes/game'
EXPECTED = 18
SAME_START = 0.002             # v9's starts_on tolerance (s)
MIN_DURATION = 9.8             # v9: window duration >= WINDOW - 0.2
REBASED_START = 1e-6           # v9: rebased start_time within 1e-6 of 0


def _load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


v9 = _load(os.path.join(HERE, '..', 'youtube-v9', 'fetch_sections.py'), 'fetch_sections_v9')
v9.OUTPUT = OUTPUT
SEALED = set(v9.SEALED)


class BotCheck(Exception):
    """YouTube asked for a sign-in or bot check and kept asking: the run stops (never a CalledProcessError, so v9's
    retry loop cannot swallow it)."""


# ---------------------------------------------------------------- pure logic (tested)

def recommended(candidates):
    """candidates.json -> v9 plan entries for the recommended uploads, in file order."""
    out = []
    for c in candidates['candidates']:
        if c['role'] != 'recommended':
            continue
        assert c['hdr']['formatId'] == '337', (c['id'], c['hdr'])
        assert c['sdr']['formatId'] in ('315', '313'), (c['id'], c['sdr'])
        out.append({'id': c['id'], 'sdr_fmt': c['sdr']['formatId'], 'duration': c['durationSeconds'],
                    'channel': c['channel'], 'title': c['title'], 'upload_date': c.get('uploadDate'),
                    'hdrResolution': c['hdr']['resolution'], 'sdrResolution': c['sdr']['resolution']})
    return out


def admit(entries, wanted, spent, expected=EXPECTED):
    """The entries to fetch. Refuses (SystemExit) a wrong recommended count, a sealed or spent upload, a duplicate,
    or a requested id that is not recommended."""
    ids = [e['id'] for e in entries]
    if len(ids) != expected or len(set(ids)) != expected:
        raise SystemExit(f'{len(ids)} recommended ids ({len(set(ids))} distinct), expected {expected}')
    bad = sorted(v for v in ids if v in SEALED or v in spent)
    if bad:
        raise SystemExit(f'sealed or already used by an earlier study: {bad}')
    stray = sorted(set(wanted) - set(ids))
    if stray:
        raise SystemExit(f'not approved (not recommended): {stray}')
    return [e for e in entries if not wanted or e['id'] in wanted]


def bot_checked(stderr):
    return any(b in stderr for b in BOT_CHECK)


def free_kb(df_output):
    """Available 1K-blocks from `df -k PATH` output (the 4th column of the last line)."""
    return int(df_output.strip().splitlines()[-1].split()[3])


def stream_checks(role, stream, resolution):
    """Header checks of one rendition's video stream -> {check: bool}. A tag ffprobe does not report is absent, so
    its check fails; the caller records the raw values beside."""
    w, h = (int(x) for x in resolution.split('x'))
    size = stream.get('width') == w and stream.get('height') == h
    if role == 'hdr':
        return {'codec vp9': stream.get('codec_name') == 'vp9',
                'VP9 profile 2': stream.get('profile') == 'Profile 2',
                '10-bit': stream.get('pix_fmt') == 'yuv420p10le',
                'transfer arib-std-b67 (HLG)': stream.get('color_transfer') == 'arib-std-b67',
                'primaries bt2020': stream.get('color_primaries') == 'bt2020',
                f'{resolution} (2160p)': size and min(w, h) == 2160}
    return {'codec vp9': stream.get('codec_name') == 'vp9',
            '8-bit': stream.get('pix_fmt') == 'yuv420p',
            'matrix bt709': stream.get('color_space') == 'bt709',
            'primaries bt709': stream.get('color_primaries') == 'bt709',
            'transfer bt709': stream.get('color_transfer') == 'bt709',
            f'{resolution}': size}


def pair_checks(hdr, sdr, window):
    """Timing checks of a cut pair from format/stream headers and the fetch record, at v9's tolerances."""
    start = lambda p: float(p['format'].get('start_time', 'nan'))
    duration = lambda p: float(p['format'].get('duration', 'nan'))
    rate = lambda p: p['streams'][0].get('r_frame_rate')
    return {'rebased start 0 (both)': abs(start(hdr)) < REBASED_START and abs(start(sdr)) < REBASED_START,
            f'duration >= {MIN_DURATION} s (both)': duration(hdr) >= MIN_DURATION and duration(sdr) >= MIN_DURATION,
            'durations within 0.2 s': abs(duration(hdr) - duration(sdr)) <= 0.2,
            'same frame rate': rate(hdr) == rate(sdr),
            f'same source start (|sdr - hdr| <= {SAME_START} s)':
                abs(window['sdrStartSeconds'] - window['hdrStartSeconds']) <= SAME_START}


# ---------------------------------------------------------------- side effects

def _env(root):
    work = f'{root}/{WORK}'
    for sub in ('tmp', 'deno', 'xdg'):
        os.makedirs(f'{work}/{sub}', exist_ok=True)
    return dict(os.environ, TMPDIR=f'{work}/tmp/', DENO_DIR=f'{work}/deno', XDG_CACHE_HOME=f'{work}/xdg')


_last_call = [0.0]
_root = [None]


def _url(video, fmt):
    """Replaces v9's _url: one paced yt-dlp -g call; the signed URL stays in memory only."""
    for attempt in range(BOT_RETRIES + 1):
        wait = PAUSE - (time.monotonic() - _last_call[0])
        if wait > 0:
            time.sleep(wait)
        done = subprocess.run([YT_DLP, '--ignore-config', '--no-cache-dir', '--no-warnings', '-g', '-f', fmt, '--',
                               f'https://www.youtube.com/watch?v={video}'],
                              capture_output=True, text=True, env=_env(_root[0]), cwd=f'{_root[0]}/{WORK}')
        _last_call[0] = time.monotonic()
        stderr = re.sub(r'https://\S+', '<url>', done.stderr)
        if done.returncode == 0:
            lines = done.stdout.split()
            assert len(lines) == 1, (video, fmt, len(lines))
            return lines[0]
        if not bot_checked(stderr):
            sys.stderr.write(stderr)
            raise subprocess.CalledProcessError(done.returncode, 'yt-dlp', stderr=stderr)
        print(video, fmt, f'bot check / sign-in wall (attempt {attempt + 1}):', stderr.strip()[:300], flush=True)
        if attempt < BOT_RETRIES:
            time.sleep(BOT_PAUSE)
    raise BotCheck(f'{video} {fmt}: bot check after {BOT_RETRIES} retries')


v9._url = _url


def _probe(path):
    out = subprocess.check_output(['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
                                   'stream=codec_name,profile,pix_fmt,width,height,color_range,color_space,'
                                   'color_transfer,color_primaries,r_frame_rate:format=start_time,duration,size',
                                   '-of', 'json', path])
    return json.loads(out)


def verify(root, record, entry):
    """Header checks of every cut window of one upload -> the fetch-record entry."""
    directory = f'{root}/{OUTPUT}/{record["video"]}'
    windows = []
    for w in record['windows']:
        row = {'tag': w['tag'], 'targetSeconds': w['targetSeconds'], 'sectionStartSeconds': w['sectionStartSeconds']}
        if 'skipped' in w:
            row['skipped'] = w['skipped']
            windows.append(row)
            continue
        row.update(hdrStartSeconds=w['hdrStartSeconds'], sdrStartSeconds=w['sdrStartSeconds'],
                   sdrMinusHDRStartSeconds=w['sdrMinusHDRStartSeconds'])
        probes, checks = {}, {}
        for role in ('hdr', 'sdr'):
            path = f'{directory}/{w["files"][role]}'
            probes[role] = _probe(path)
            s, f = probes[role]['streams'][0], probes[role]['format']
            row[role] = {'file': w['files'][role], 'formatId': record['formats'][role],
                         'bytes': os.path.getsize(path),
                         'header': {k: s.get(k) for k in ('codec_name', 'profile', 'pix_fmt', 'width', 'height',
                                                          'color_range', 'color_space', 'color_transfer',
                                                          'color_primaries', 'r_frame_rate')}
                         | {'start_time': f.get('start_time'), 'duration': f.get('duration')}}
            resolution = entry['hdrResolution' if role == 'hdr' else 'sdrResolution']
            checks.update({f'{role}: {k}': v for k, v in stream_checks(role, s, resolution).items()})
        checks.update({f'pair: {k}': v for k, v in pair_checks(probes['hdr'], probes['sdr'], w).items()})
        row['checks'] = checks
        row['passed'] = all(checks.values())
        windows.append(row)
    cut = [w for w in windows if 'skipped' not in w]
    return {'video': record['video'], 'channel': record['channel'], 'formats': record['formats'],
            'durationSeconds': record['durationSeconds'], 'windowsCut': len(cut),
            'bytesKept': sum(w['hdr']['bytes'] + w['sdr']['bytes'] for w in cut),
            'allChecksPassed': bool(cut) and all(w['passed'] for w in cut), 'windows': windows}


def _sweep(root, video, whole=False):
    """Removes a failed upload's leftovers (sections, half-cut files; with whole=True its directory)."""
    directory = f'{root}/{OUTPUT}/{video}'
    patterns = ['*'] if whole else ['*_section.mkv', '*.abs.mkv', '*.partial.mp4']
    for pattern in patterns:
        for path in glob.glob(f'{directory}/{pattern}'):
            os.remove(path)
    if whole and os.path.isdir(directory):
        os.rmdir(directory)


def _spent(root):
    videos = set()
    for path in EARLIER:
        videos |= {p['video'] for p in json.load(open(f'{root}/{path}'))['pairs'] if 'video' in p}
    return videos


def _versions():
    ytdlp = subprocess.check_output([YT_DLP, '--version'], text=True).strip()
    ffmpeg = subprocess.check_output(['ffmpeg', '-hide_banner', '-version'], text=True).splitlines()[0]
    return {'yt-dlp': ytdlp, 'ffmpeg': ffmpeg}


def _save(root, state):
    path = f'{root}/{RECORD}'
    json.dump(state, open(path + '.partial', 'w'), indent=1, ensure_ascii=False)
    os.replace(path + '.partial', path)


def main():
    root = os.path.abspath(sys.argv[1])
    args = sys.argv[2:]
    verify_only = '--verify-only' in args
    wanted = [a for a in args if a != '--verify-only']
    _root[0] = root
    os.makedirs(f'{root}/{WORK}/tmp', exist_ok=True)
    os.environ.update(TMPDIR=f'{root}/{WORK}/tmp/', DENO_DIR=f'{root}/{WORK}/deno',
                      XDG_CACHE_HOME=f'{root}/{WORK}/xdg')
    entries = admit(recommended(json.load(open(f'{root}/{CANDIDATES}'))), wanted, _spent(root))
    try:
        state = json.load(open(f'{root}/{RECORD}'))
    except FileNotFoundError:
        state = {'note': 'v10 Test fetch: the 18 recommended uploads of candidates.json, by v9\'s section fetcher. '
                         'Header checks from ffprobe stream/format headers only; no frame was decoded.',
                 'method': {'fractions': list(v9.FRACTIONS), 'sectionSeconds': [-v9.PRE, v9.POST],
                            'windowSeconds': v9.WINDOW, 'maxKeyframeGapSeconds': v9.MAX_GAP,
                            'hdrFormat': '337', 'sdrFormat': '315, else 313 (per candidates.json)'},
                 'uploads': {}, 'events': []}
    state['tools'] = _versions()
    stop = None
    for entry in entries:
        video = entry['id']
        record_path = f'{root}/{OUTPUT}/{video}/record.json'
        if verify_only:
            if os.path.exists(record_path):
                old = state['uploads'].get(video, {})
                row = verify(root, json.load(open(record_path)), entry)
                row.update({k: old[k] for k in ('freeKBBefore', 'startedAt') if k in old})
                state['uploads'][video] = row
            continue
        df = subprocess.check_output(['df', '-k', DF_VOLUME], text=True)
        free = free_kb(df)
        print(video, f'free {free / 1024 / 1024:.2f} GiB', flush=True)
        if free < MIN_FREE_KB:
            stop = f'free space {free} KB below {MIN_FREE_KB} KB before {video}'
            break
        started = datetime.datetime.now().isoformat(timespec='seconds')
        try:
            record = v9.fetch(root, entry)
        except BotCheck as error:
            _sweep(root, video, whole=True)
            stop = f'bot check: {error}'
            state['uploads'][video] = {'video': video, 'failed': stop, 'startedAt': started}
            break
        except (SystemExit, AssertionError, subprocess.CalledProcessError, ValueError, OSError) as error:
            reason = f'{type(error).__name__}: {re.sub(r"https://\S+", "<url>", str(error))[:500]}'
            print(video, 'FAILED', reason, flush=True)
            _sweep(root, video, whole=True)
            state['uploads'][video] = {'video': video, 'failed': reason, 'startedAt': started}
            state['events'].append({'video': video, 'at': started, 'event': 'failed', 'reason': reason})
            _save(root, state)
            continue
        row = verify(root, record, entry)
        row['freeKBBefore'] = free
        row['startedAt'] = state['uploads'].get(video, {}).get('startedAt', started)
        state['uploads'][video] = row
        _save(root, state)
        print(video, row['windowsCut'], 'windows,', row['bytesKept'], 'bytes, checks',
              'passed' if row['allChecksPassed'] else 'FAILED', flush=True)
    if stop:
        state['events'].append({'at': datetime.datetime.now().isoformat(timespec='seconds'), 'event': 'stopped',
                                'reason': stop})
        print('STOPPED:', stop, flush=True)
    _save(root, state)
    if stop:
        raise SystemExit(1)


if __name__ == '__main__':
    main()
