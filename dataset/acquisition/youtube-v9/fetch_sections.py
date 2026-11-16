"""Fetches the v9 Test windows (main block: 18 K-pop uploads, user-approved 2026-11-15) without downloading whole uploads.

Per upload and per window fraction (20/40/70% of the duration, v2's rule):
- stream-copies an 18 s section [target - 6, target + 12] of the VP9.2 HLG rendition (format 337) and of the automatic
  SDR rendition (315, else 313) straight from YouTube, keeping the source timestamps (-copyts);
- picks the window start with v2's rule over a 6 s lookback (v2 looked back 30 s over whole files): among HDR keyframes
  in [target - 6, target], the one with the nearest SDR keyframe (gap <= 1.5 s); the SDR starts at that keyframe;
- stream-copies the 10 s windows out of the sections and deletes the sections.
A window with no keyframe in the lookback is skipped and recorded, never moved.

Only ffprobe (packet headers) and stream copy touch the media: these are Test uploads, unseen until v9's one-shot Test.
Signed stream URLs are never written to disk.

Usage: python3 -I fetch_sections.py REPO_ROOT PLAN_JSON [ID ...]
"""
import json
import os
import re
import subprocess
import sys
import time

OUTPUT = 'data_video/youtube-v9-sections'
FRACTIONS = (0.2, 0.4, 0.7)
PRE, POST, WINDOW = 6, 12, 10
MAX_GAP = 1.5
YT_DLP = '/opt/homebrew/bin/yt-dlp'
SEALED = {'rTyxh15BCsw', 'LdlEgjn61AE'}


def choose(hdr_keys, sdr_keys, target, lookback=PRE, max_gap=MAX_GAP):
    """v2's window start: (hdr_start, sdr_start), or None when no HDR keyframe in [target - lookback, target] has an
    SDR keyframe within max_gap."""
    if not sdr_keys:
        return None
    options = [(min(abs(s - h) for s in sdr_keys), -h, h) for h in hdr_keys if target - lookback <= h <= target]
    if not options:
        return None
    gap, _, h = min(options)
    if gap > max_gap:
        return None
    return h, min(sdr_keys, key=lambda k: (abs(k - h), -k))


def covers(last_pts, start, window=WINDOW):
    """A section reaches the end of a window starting at `start` (a dropped connection can cut it short with exit 0)."""
    return last_pts >= start + window - 0.1


def starts_on(first_pts, start):
    """A cut window begins on the chosen keyframe, not on an earlier one the seek fell back to."""
    return abs(first_pts - start) <= 0.002


def _packet_times(path):
    out = _sh('ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'packet=pts_time', '-of', 'csv=p=0',
              path)
    return [float(t) for t in out.split() if t.replace('.', '', 1).isdigit()]


def _sh(*arguments):
    return subprocess.check_output(arguments).decode()


def _keyframes(path):
    out = _sh('ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'packet=pts_time,flags',
              '-of', 'csv=p=0', path)
    return sorted({round(float(t), 3) for t, flags in (line.split(',')[:2] for line in out.split() if ',' in line)
                   if 'K' in flags and t != 'N/A'})


def _start_time(path):
    return float(_sh('ffprobe', '-v', 'error', '-show_entries', 'format=start_time', '-of', 'csv=p=0', path).strip())


def _duration(path):
    return float(_sh('ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', path).strip())


def _url(video, fmt):
    lines = _sh(YT_DLP, '--no-warnings', '-g', '-f', fmt, '--', f'https://www.youtube.com/watch?v={video}').split()
    assert len(lines) == 1, (video, fmt, len(lines))
    return lines[0]


def _ffmpeg(*arguments, timeout=600):
    """ffmpeg at low priority; its stderr is passed on with signed URLs redacted. A run past `timeout` seconds (a
    stalled connection) is killed and reported as a failure, so the caller's retry takes over."""
    try:
        done = subprocess.run(['nice', '-n', '19', 'ffmpeg', '-hide_banner', '-nostdin', '-loglevel', 'error', '-y',
                               *arguments], stderr=subprocess.PIPE, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        sys.stderr.write(f'ffmpeg killed after {timeout} s\n')
        raise subprocess.CalledProcessError(-9, 'ffmpeg')
    if done.stderr:
        sys.stderr.write(re.sub(r'https://\S+', '<url>', done.stderr))
    if done.returncode:
        raise subprocess.CalledProcessError(done.returncode, 'ffmpeg')


def _section(video, fmt, urls, role, begin, section, attempts=4):
    """Stream-copies [begin, begin + PRE + POST] of one rendition. A dropped connection is retried with a fresh URL;
    the signed URL never reaches an error message or a log."""
    for attempt in range(attempts):
        try:
            # Input-side -t: with -copyts an output -t would end at that absolute timestamp.
            # -rw_timeout (microseconds): a read that stalls for 30 s fails instead of waiting forever.
            _ffmpeg('-rw_timeout', '30000000', '-reconnect', '1', '-reconnect_on_network_error', '1',
                    '-reconnect_delay_max', '10',
                    '-ss', f'{begin:.3f}', '-t', str(PRE + POST), '-i', urls[role], '-map', '0:v:0', '-c', 'copy',
                    '-copyts', section)
            return
        except subprocess.CalledProcessError as error:
            print(video, role, f'section at {begin:.3f} failed (exit {error.returncode}), attempt {attempt + 1}',
                  flush=True)
            if attempt + 1 == attempts:
                break
            time.sleep(15 * (attempt + 1))
            try:
                urls[role] = _url(video, fmt)
            except subprocess.CalledProcessError:
                print(video, role, 'fresh URL failed; retrying with the old one', flush=True)
    raise SystemExit(f'{video} {role}: section at {begin:.3f} failed {attempts} times')


def fetch(root, entry):
    video = entry['id']
    if video in SEALED:
        raise SystemExit(f'{video} is sealed; it is never opened')
    directory = f'{root}/{OUTPUT}/{video}'
    os.makedirs(directory, exist_ok=True)
    record_path = f'{directory}/record.json'
    if os.path.exists(record_path):
        print(video, 'done already', flush=True)
        return json.load(open(record_path))
    formats = {'hdr': '337', 'sdr': entry['sdr_fmt']}
    urls = {role: _url(video, fmt) for role, fmt in formats.items()}
    duration = float(entry['duration'])
    windows = []
    for fraction in FRACTIONS:
        tag = f'w{int(round(fraction * 100)):02d}'
        target = duration * fraction
        begin = max(0.0, target - PRE)
        sections, keys = {}, {}
        for role in ('hdr', 'sdr'):
            section = f'{directory}/{video}_{role}_{tag}_section.mkv'
            _section(video, formats[role], urls, role, begin, section)
            sections[role], keys[role] = section, _keyframes(section)
        picked = choose(keys['hdr'], keys['sdr'], target)
        window = {'tag': tag, 'targetSeconds': round(target, 3), 'sectionStartSeconds': round(begin, 3),
                  'hdrKeyframes': keys['hdr'], 'sdrKeyframes': keys['sdr']}
        if picked is None:
            window['skipped'] = f'no HDR keyframe in [{target - PRE:.3f}, {target:.3f}] with an SDR keyframe within {MAX_GAP} s'
        else:
            h, s = picked
            files = {}
            for role, start in (('hdr', h), ('sdr', s)):
                last = max(_packet_times(sections[role]))
                assert covers(last, start), (video, tag, role, 'section ends at', last, 'before the window does')
                output = f'{directory}/{video}_{role}_{tag}_10s.mp4'
                absolute, partial = output + '.abs.mkv', output + '.partial.mp4'
                # Input -ss counts from the section's own start time; +1 ms keeps the seek on this keyframe.
                offset = start - _start_time(sections[role]) + 0.001
                # Input-side -t again: with -copyts an output -t would end at that absolute timestamp.
                _ffmpeg('-ss', f'{offset:.4f}', '-t', str(WINDOW), '-i', sections[role], '-map', '0:v:0', '-c', 'copy',
                        '-copyts', absolute)
                first = min(_packet_times(absolute))
                assert starts_on(first, start), (video, tag, role, 'window starts at', first, 'not', start)
                _ffmpeg('-i', absolute, '-map', '0:v:0', '-c', 'copy', '-avoid_negative_ts', 'make_zero',
                        '-bsf:v', 'setts=ts=TS-STARTPTS', '-movflags', '+faststart', partial)
                os.remove(absolute)
                assert abs(_start_time(partial)) < 1e-6, (partial, 'start')
                assert _duration(partial) >= WINDOW - 0.2, (partial, _duration(partial))
                os.replace(partial, output)
                files[role] = os.path.basename(output)
            window.update(hdrStartSeconds=h, sdrStartSeconds=s, sdrMinusHDRStartSeconds=round(s - h, 3), files=files)
        for section in sections.values():
            os.remove(section)
        windows.append(window)
        print(video, tag, window.get('skipped') or (window['hdrStartSeconds'], window['sdrStartSeconds']), flush=True)
    record = {'video': video, 'channel': entry['channel'], 'title': entry['title'], 'uploadDate': entry.get('upload_date'),
              'durationSeconds': duration, 'formats': formats, 'sourceURL': f'https://www.youtube.com/watch?v={video}',
              'windows': windows}
    json.dump(record, open(record_path, 'w'), indent=1, ensure_ascii=False)
    return record


def main():
    root, plan = sys.argv[1], json.load(open(sys.argv[2]))
    wanted = set(sys.argv[3:])
    for entry in plan['main']:
        if not wanted or entry['id'] in wanted:
            fetch(root, entry)


if __name__ == '__main__':
    main()
