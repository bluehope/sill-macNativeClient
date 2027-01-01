"""Aggregate only the final, no-build series. Run after analyze.py."""
import csv
from pathlib import Path
from statistics import median
def read(file):
    with Path('evidence',file+'.csv').open() as f:
        return [row for row in csv.DictReader(f) if row['arm'] in ('base','early','tuned','tail') and
                int(row['tag'][-1]) >= {'base':2,'early':3,'tuned':1,'tail':3}[row['arm']]]
def total(group,key):
    return sum(int(r[key]) for r in group)
def mid(group,key):
    values=[float(r[key]) for r in group if r[key]]
    return round(median(values),1) if values else ''
def save(file,summary):
    if not summary:return
    with Path('evidence',file+'.csv').open('w') as f:
        out=csv.DictWriter(f,fieldnames=summary[0])
        out.writeheader()
        out.writerows(summary)
resize=read('resize')
loss=read('loss')
rs=[]
ls=[]
for arm in ['base','early','tuned','tail']:
    for test in ('drag','step','grid'):
        for direction in ('host','client'):
            group=[r for r in resize if (r['arm'],r['task'],r['direction'])==(arm,test,direction)]
            n=len(group)
            if not n:continue
            rs.append(dict(arm=arm,case=test,side=direction,n=n,correct=total(group,'correct'),
                    mean_restarts=total(group,'restarts')/n,mean_keys=total(group,'keys')/n,
                    mean_MB=round(total(group,'video_bytes')/1e6/n,3),
                    max_gap_ms=max(float(r['max_gap_ms']) for r in group),max_send_ms=max(float(r['max_send_gap_ms']) for r in group),client_final_ms=mid(group,'client_final_ms')))
    for kind in ('normal','last','double'):
        allrows=[r for r in loss if r['arm']==arm and r['kind']==kind]
        group=[r for r in allrows if int(r['valid'])]
        if not group:continue
        seen=[float(r['display_ms']) for r in group if r['display_ms']]
        ls.append(dict(arm=arm,case=kind,n=len(allrows),valid=len(group),seen=len(seen),
                median_ms=mid(group,'display_ms'),max_ms=max(seen,default=''),over1s=sum(t>1000 for t in seen),
                fast=total(group,'fast'),keys=total(group,'keys'),mean_kB=round(total(group,'video_bytes')/len(group)/1e3,1),
                drop_to_key_ms=mid(group,'drop_to_key_ms')))
save('resize-summary',rs)
save('loss-summary',ls)
