"""Paired on/off comparison of identical global search candidates.
Usage: python3 -I compare.py <off-variant-dir> <on-variant-dir>"""
import json,lzma,sys,statistics as S,collections
def load(v): return json.load(lzma.open(v+"/data-video-v4-final.json.xz","rt"))
a=load(sys.argv[1])
b=load(sys.argv[2])
ds=json.load(open('dataset-v4-final.json'))
fam={}
def walk(o):
    if isinstance(o,dict):
        pid=o.get('pairID') or o.get('id'); f=o.get('contentFamily') or o.get('family')
        if isinstance(pid,str) and isinstance(f,str): fam[pid]=f
        for v in o.values(): walk(v)
    elif isinstance(o,list):
        for v in o: walk(v)
walk(ds)
if not fam:
    walk(json.load(open('/Volumes/game/sdr2hdr/data_video/open-content-v2/manifest.json')))
print('families',collections.Counter(fam.values()))
A={x['id']:x for x in a['globalCandidates']}; B={x['id']:x for x in b['globalCandidates']}
ids=sorted(A,key=lambda i:A[i]['tune']['metrics']['objective'])
def famobj(c,split='tune'):
    d=collections.defaultdict(list)
    for v in c[split]['videos']: d[fam.get(v['pairID'],'?')].append(v['metrics']['objective'])
    return {k:S.mean(v) for k,v in d.items()}
for label,sel in (('all 128',ids),('best 16 (off)',ids[:16])):
    print('--',label,'Tune')
    r=collections.defaultdict(list); tot=[]
    for i in sel:
        fa,fb=famobj(A[i]),famobj(B[i])
        for k in fa: r[k].append(fb[k]/fa[k])
        tot.append(S.mean(fb.values())/S.mean(fa.values()))
    for k in sorted(r): print(f'  {k:32s} median on/off {S.median(r[k]):.3f}  min {min(r[k]):.3f} max {max(r[k]):.3f}')
    print(f'  family-balanced               median {S.median(tot):.3f} min {min(tot):.3f} max {max(tot):.3f}')
# pairs
r=collections.defaultdict(list)
for i in ids[:16]:
    oa={v['pairID']:v['metrics']['objective'] for v in A[i]['tune']['videos']}
    ob={v['pairID']:v['metrics']['objective'] for v in B[i]['tune']['videos']}
    for k in oa: r[k].append(ob[k]/oa[k])
print('-- worst/best pairs (best 16, Tune)')
s=sorted(r,key=lambda k:-S.median(r[k]))
for k in s[:5]+s[-3:]: print(f'  {k:30s} {fam.get(k,"?"):28s} {S.median(r[k]):.3f}')
# validation: common ids
VA={x['id']:x for x in a['validationCandidates']}; VB={x['id']:x for x in b['validationCandidates']}
common=[i for i in VA if i in VB and i.startswith('global')]
print('common validation globals',len(common))
for k in ('objective','temporalFlicker','highlightError','highlightPumping','temporalLuminanceError'):
    for sp in ('tune','validation'):
        ra=[VA[i][sp]['metrics'][k] for i in common]; rb=[VB[i][sp]['metrics'][k] for i in common]
        if ra: print(f'  {k:26s} {sp:10s} off {S.median(ra):.5f} on {S.median(rb):.5f} ratio {S.median([y/x for x,y in zip(ra,rb)]):.3f}')
r=collections.defaultdict(list); tot=[]
for i in common:
    fa,fb=famobj(VA[i],'validation'),famobj(VB[i],'validation')
    for k in fa: r[k].append(fb[k]/fa[k])
    tot.append(S.mean(fb.values())/S.mean(fa.values()))
print('-- Validation families')
for k in sorted(r): print(f'  {k:32s} median on/off {S.median(r[k]):.3f}')
if tot: print(f'  family-balanced               median {S.median(tot):.3f}')
print('v2 val flicker', a['baseline']['v2-validation']['metrics']['temporalFlicker'], 'highlightError', a['baseline']['v2-validation']['metrics']['highlightError'])
