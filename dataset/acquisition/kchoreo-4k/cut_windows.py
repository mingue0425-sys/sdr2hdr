"""Cuts fixed 10 s windows from the 4K K-Choreo HDR/SDR uploads (data_video/4K, HDR_SDR_pairs_4K_2, _3) and writes
data_video/kchoreo-4k/manifest.json for the preset study (HDRCalibrate preset-study).

Same cut as dataset/acquisition/open-content-v2/add_kchoreo_from_list.py, decided before any decode:
- windows sit at 20%, 40% and 70% of the duration. These uploads (formats 337/315) key every 5 s in HDR and every
  5.033 s in SDR, so the renditions share almost no keyframe. Each rendition therefore starts at its own keyframe:
  among HDR keyframes in [target - 30 s, target], the one with the nearest SDR keyframe (ties: the later one); the
  SDR starts at that nearest keyframe. The start offset (recorded, at most 1.5 s) is recovered by the alignment
  matcher, which searches -2...+2 s;
- stream copy (no re-encode), rebased to start at 0, 10 s, mp4;
- the split byte parts (hdr.webm.part000...) are read through ffmpeg's concat protocol, so no joined copy is written.

Splits are by upload and inherit open-content-v2: uploads already in its Tune stay Tune, uploads in its Validation stay
Validation, and the 7 uploads in no manifest form Test. rTyxh15BCsw is a sealed Frozen ID (only its info JSON is
here) and is never read. data_video/4K/jIv-ebTYGrU is an incomplete copy; the complete one in _2 is used.

Usage: python3 -I cut_windows.py REPO_ROOT
"""
import json, os, subprocess, sys
root = sys.argv[1]
TUNE = ['9AUdaAiXoXA', 'fPWoqFuf6OI', 'OeDWcncRfwc', 'jIv-ebTYGrU', 'rjQX-XKilF8', 'xWyeg5qYL2I', 'pxMhfO-0VXk']
VALIDATION = ['0FCM13lr2xU', '72EnmzVeOOw', 'BXa_OjjJIDY', 'Yy5W59zJn_A', 'ptNuFAIfykE', 'sQcbGTVzzVQ', 'yFTAYXDTjqI',
              'BQPWd1npLic', 'fKBftf9P-7U']
TEST = ['1ids5z_DRPo', 'EEUR2TRM9XQ', 'ShWikZ_Kbnk', 'uTsDU-BrS0U', 'Zsm9Sf4D9LY', 'a2RiqFAohlo', 'nI6Zp5P13Ow']
SEALED = {'rTyxh15BCsw'}
FRACTIONS = (0.20, 0.40, 0.70)
FOLDERS = ['data_video/4K', 'data_video/HDR_SDR_pairs_4K_2', 'data_video/HDR_SDR_pairs_4K_3']
out_root = f'{root}/data_video/kchoreo-4k'

def sh(*a): return subprocess.check_output(a).decode()

def source(vid, role):
    for folder in reversed(FOLDERS):  # later batches hold the complete copy of jIv-ebTYGrU
        d = f'{root}/{folder}/{vid}'
        if vid == 'jIv-ebTYGrU' and folder == 'data_video/4K':
            continue
        if os.path.isdir(d):
            parts = sorted(p for p in os.listdir(d) if p.startswith(f'{role}.webm.part'))
            if parts:
                return 'concat:' + '|'.join(f'{d}/{p}' for p in parts), d
            if os.path.exists(f'{d}/{role}.webm'):
                return f'{d}/{role}.webm', d
    raise SystemExit(f'no {role} rendition for {vid}')

def keys(src):
    out = sh('ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'packet=pts_time,flags', '-of', 'csv=p=0', src)
    return {round(float(t), 3) for t, fl in (l.split(',')[:2] for l in out.split() if ',' in l) if 'K' in fl and t != 'N/A'}

def title(d):
    try:
        return json.load(open(f'{d}/hdr.info.json')).get('title', '')
    except Exception:
        return ''

pairs = []
for split, videos in (('tune', TUNE), ('validation', VALIDATION), ('test', TEST)):
    for vid in videos:
        assert vid not in SEALED
        hdr, d = source(vid, 'hdr')
        sdr, _ = source(vid, 'sdr')
        dur = float(sh('ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', hdr).strip())
        hkeys, skeys = sorted(keys(hdr)), sorted(keys(sdr))
        os.makedirs(f'{out_root}/{vid}', exist_ok=True)
        for fraction in FRACTIONS:
            target = dur * fraction
            options = [(min(abs(s - h) for s in skeys), -h, h) for h in hkeys if target - 30 <= h <= target]
            assert options, (vid, fraction)
            gap, _, h = min(options)
            assert gap <= 1.5, (vid, fraction, gap)
            s = min(skeys, key=lambda k: (abs(k - h), -k))
            starts = {'hdr': h, 'sdr': s}
            tag = f'w{int(round(fraction * 100)):02d}'
            files = {}
            for role, src in (('hdr', hdr), ('sdr', sdr)):
                start = starts[role]
                o = f'{out_root}/{vid}/{vid}_{role}_{tag}_10s.mp4'
                if not os.path.exists(o):
                    subprocess.check_call(['ffmpeg', '-hide_banner', '-nostdin', '-loglevel', 'error', '-y', '-ss', str(start),
                                           '-i', src, '-map', '0:v:0', '-c', 'copy', '-t', '10', '-avoid_negative_ts', 'make_zero',
                                           '-bsf:v', 'setts=ts=TS-STARTPTS', '-movflags', '+faststart', o])
                st = sh('ffprobe', '-v', 'error', '-show_entries', 'format=start_time', '-of', 'csv=p=0', o).strip()
                assert abs(float(st)) < 1e-6, (o, st)
                files[role] = o.replace(out_root + '/', '')
            pairs.append({'id': f'k4k_{vid}_{tag}', 'video': vid, 'split': split, 'contentFamily': 'K-Choreo',
                          'sdr': files['sdr'], 'hdr': files['hdr'], 'hdrStartSeconds': h, 'sdrStartSeconds': s,
                          'sdrMinusHDRStartSeconds': round(s - h, 3), 'durationSeconds': 10,
                          'sourceDurationSeconds': dur, 'title': title(d),
                          'sourceURL': f'https://www.youtube.com/watch?v={vid}'})
            print(pairs[-1]['id'], split, h, s, flush=True)

json.dump({'version': 1, 'note': 'K-Choreo 4K preset study: YouTube VP9.2 HLG rendition (format 337) and its automatic '
           'BT.709 SDR rendition (format 315) of the same upload. Split by upload; see cut_windows.py.',
           'pairs': pairs}, open(f'{out_root}/manifest.json', 'w'), indent=2, ensure_ascii=False)
print(len(pairs), 'pairs')
