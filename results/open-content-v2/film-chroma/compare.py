"""Paired comparison of identical global search candidates between two variants (A = without toe, B = with toe).

Usage (from this folder): python3 -I compare.py <variant-A-dir> <variant-B-dir>  (here: A = ../shadow-toe/v4-shape-toe-ythlg2)
Ratios are B / A; below 1 means B is closer to the HDR master.
"""
import collections
import json
import lzma
import statistics as S
import sys

FILM = ('Netflix Sol Levante', 'ASC StEM3 Warped Cybercity', 'ASC StEM2', 'Netflix Sparks')
METRICS = ('objective', 'underSaturationRatio', 'overSaturationRatio', 'saturationError', 'chromaError', 'hueMeanError', 'highChromaHueError', 'skinLikeHueError', 'luminanceError', 'highlightError')


def load(v):
    try:
        return json.load(open(v + '/data-video-v4-final.json'))
    except FileNotFoundError:
        return json.load(lzma.open(v + '/data-video-v4-final.json.xz', 'rt'))


manifest = json.load(open('../../../data_video/open-content-v2/manifest.json'))
fam = {p['id']: p['contentFamily'] for p in manifest['pairs'] if p['split'] != 'frozen'}
a, b = load(sys.argv[1]), load(sys.argv[2])
A = {x['id']: x for x in a['globalCandidates']}
B = {x['id']: x for x in b['globalCandidates']}
ids = sorted(A, key=lambda i: A[i]['tune']['metrics']['objective'])


def per_family(c, split, metric='objective'):
    d = collections.defaultdict(list)
    for v in c[split]['videos']:
        d[fam.get(v['pairID'], '?')].append(v['metrics'][metric])
    return {k: S.mean(v) for k, v in d.items()}


def ratio(x, y):
    return y / x if x > 0 else (1.0 if y == 0 else float('inf'))


def family_table(cands_a, cands_b, sel, split):
    r = collections.defaultdict(list)
    tot = []
    for i in sel:
        fa, fb = per_family(cands_a[i], split), per_family(cands_b[i], split)
        for k in fa:
            r[k].append(fb[k] / fa[k])
        tot.append(S.mean(fb.values()) / S.mean(fa.values()))
    for k in sorted(r):
        print(f'  {k:32s} median B/A {S.median(r[k]):.3f}  min {min(r[k]):.3f}  max {max(r[k]):.3f}')
    print(f'  {"family-balanced":32s} median B/A {S.median(tot):.3f}  min {min(tot):.3f}  max {max(tot):.3f}')


def film_metrics(cands_a, cands_b, sel, split):
    for metric in METRICS:
        row = []
        for family in FILM:
            va, vb = [], []
            for i in sel:
                fa, fb = per_family(cands_a[i], split, metric), per_family(cands_b[i], split, metric)
                if family in fa:
                    va.append(fa[family])
                    vb.append(fb[family])
            if va:
                row.append(f'{family.split()[-1][:9]:>9s} {S.median(va):.4f}->{S.median(vb):.4f}')
        if row:
            print(f'  {metric:22s} ' + ' | '.join(row))


print(f'== Tune, best 16 of A ({len(ids)} global candidates paired)')
family_table(A, B, ids[:16], 'tune')
print('  film metrics (median over candidates, A -> B):')
film_metrics(A, B, ids[:16], 'tune')
print('== Tune, all paired candidates')
family_table(A, B, ids, 'tune')

r = collections.defaultdict(list)
for i in ids[:16]:
    oa = {v['pairID']: v['metrics']['objective'] for v in A[i]['tune']['videos']}
    ob = {v['pairID']: v['metrics']['objective'] for v in B[i]['tune']['videos']}
    for k in oa:
        r[k].append(ob[k] / oa[k])
print('== Tune pairs, best 16 (worst five, best three)')
s = sorted(r, key=lambda k: -S.median(r[k]))
for k in s[:5] + s[-3:]:
    print(f'  {k:30s} {fam.get(k, "?"):28s} {S.median(r[k]):.3f}')

VA = {x['id']: x for x in a['validationCandidates']}
VB = {x['id']: x for x in b['validationCandidates']}
common = [i for i in VA if i in VB and i.startswith('global')]
print(f'== Validation, {len(common)} global candidates evaluated in both')
if common:
    family_table(VA, VB, common, 'validation')
    print('  film metrics (median over candidates, A -> B):')
    film_metrics(VA, VB, common, 'validation')
    r = collections.defaultdict(list)
    for i in common:
        oa = {v['pairID']: v['metrics']['objective'] for v in VA[i]['validation']['videos']}
        ob = {v['pairID']: v['metrics']['objective'] for v in VB[i]['validation']['videos']}
        for k in oa:
            r[k].append(ob[k] / oa[k])
    print('  film pairs:')
    for k in sorted(r):
        if fam.get(k) in FILM:
            print(f'    {k:30s} {fam[k]:28s} {S.median(r[k]):.3f}')

for name, d in (('A', a), ('B', b)):
    sel = d.get('selection') or d.get('selectedCandidate') or {}
    print(name, 'verdict', d.get('verdict'), 'selected', sel.get('id') if isinstance(sel, dict) else sel)
