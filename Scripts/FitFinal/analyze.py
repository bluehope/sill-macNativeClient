"""From a private results folder, join each Studio window and fault with the paired Viewer log.
Never subtract uptime across machines. App video bytes exclude transport/control overhead.
"""
from pathlib import Path
import csv, re, statistics as stats

def rows(file):
    return [s.split() for s in Path('logs',file).read_text().splitlines() if s.strip()]

def save(name, data):
    if not data: return
    with Path('evidence',name+'.csv').open('w') as f:
        writer=csv.DictWriter(f,fieldnames=data[0])
        writer.writeheader()
        writer.writerows(data)

windows={}
for r in rows('size.log'):
    if r[0]=='ready':
        current=windows[r[1]]=[]
    elif r[0]=='resized':
        current.append((float(r[1]),int(r[2])*2,int(r[3])*2))
faults={}
for r in rows('stage.log'):
    if r[0]=='action' and r[1].startswith('input-loss'):
        events=faults[r[1][10:]]=[]
    if r[0]=='fault':
        events.append((int(r[1]),int(r[2]),float(r[3])))

resize=[]
loss=[]
for file in sorted(Path('logs').glob('*-host.log')):
    if not file.stat().st_size:continue
    tag=file.name.split('-')[0]
    arm,task=re.fullmatch(r'(base|early|fit|tail|tuned)(drag|grid|loss|step)\d+',tag).groups()
    h=[(float(r[2]),r[1],*r[3:]) for r in rows(file.name) if r[0]=='FitLab']
    v=rows(tag+'-viewer.log')
    frames=[(float(r[1]),int(r[2]),int(r[3])) for r in v if r[0]=='sample']
    assert any(f[1:]==(5120,2880) for f in frames),tag
    if task=='loss':
        signals=faults[tag]
        result={int(r[2]):round(float(r[3]),2) if r[0]=='response' else None for r in v if r[0] in ('response','miss')}
        assert list(result)==[s[0] for s in signals]==list(range(1,10)),tag
        for idx,mode,start in signals:
            stop=signals[idx][2] if idx<len(signals) else float('inf')
            block=[r for r in h if start<=r[0]<stop]
            types=[r[1] for r in block]
            sent=[r for r in block if r[1]=='sent']
            cuts=[r[0] for r in block if r[1]=='loseLast']
            keys=[r[0] for r in sent if r[3]=='1']
            valid=(types.count('loseLast')==int(mode!=1) and types.count('loseKey')==int(mode==0)
                   and (mode==1 or not any(r[0]<cuts[0] for r in sent))
                   and (mode!=0 or types.index('loseLast')<types.index('loseKey')))
            loss.append(dict(tag=tag,arm=arm,pulse=idx,kind=['double','normal','last'][mode],
                        valid=int(valid),display_ms=result[idx],fast=types.count('ask'),keys=len(keys),
                        video_bytes=sum(int(r[2]) for r in sent),
                        drop_to_key_ms=round((keys[0]-cuts[0])*1000,2) if keys and cuts else None))
        continue
    wid=next(r[2] for r in v if r[0]=='fixture' and r[2]!='0')
    moves=windows[wid]
    splits=[i for i in range(1,len(moves)) if moves[i][0]-moves[i-1][0]>1.45]
    assert len(splits)==1,(tag,splits)
    for direction,part in [('host',moves[:splits[0]]),('client',moves[splits[0]:])]:
        begin,end=[float(r[1]) for r in v if r[0]=='event' and r[2] in ('begin','end') and r[3]==direction]
        visible=[r for r in frames if begin<=r[0]<=end]
        target=part[-1][1:]
        start,stop=part[0][0],part[-1][0]+1.25
        block=[r for r in h if start<=r[0]<stop]
        sent=[r for r in block if r[1]=='sent']
        # The same Studio clock is used for the resize notifications and
        # server send timestamps. Count real changes inside the longest gap.
        gap_s, gap_start, gap_end=max(((b[0]-a[0],a[0],b[0]) for a,b in zip(sent,sent[1:])),default=(0,0,0))
        changes=sum(gap_start<t<gap_end for t,_,_ in part)
        gap=max([b[0]-a[0] for a,b in zip(visible,visible[1:])],default=0)
        first=next((i for i in range(len(visible)-1,-1,-1) if visible[i][1:]!=target),-1)+1
        matched=bool(visible and visible[-1][1:]==target)
        want={'drag':(4384,2466),'step':(3392,1908),'grid':(2200,1280)}[task]
        delay=None
        already=False
        if direction=='client' and matched and target==want:
            command=max(float(r[1]) for r in v if r[0]=='event' and r[2]=='size')
            # A size-constrained app can already be at the final grid cell
            # before a second request maps to it. No transition to time.
            already=visible[first][0]<command
            if not already:
                delay=round((visible[first][0]-command)*1000,2)
        resize.append(dict(tag=tag,arm=arm,task=task,direction=direction,window=wid,moves=len(part),
            duration_s=round(stop-start,3),restarts=sum(r[1]=='encoder' for r in block),
            keys=sum(r[3]=='1' for r in sent),video_bytes=sum(int(r[2]) for r in sent),
            max_gap_ms=round(gap*1000,2),max_send_gap_ms=round(gap_s*1000,2),moves_in_send_gap=changes,samples=len(visible),requested_px='%dx%d'%want,studio_px='%dx%d'%target,
            viewer_px='%dx%d'%visible[-1][1:] if visible else None,matched=int(matched),correct=int(matched and target==want),
            already_at_target=int(already),client_final_ms=delay))
save('resize',resize)
save('loss',loss)
for row in resize:
    print(row['tag'],row['direction'],row['moves'],row['restarts'],round(row['video_bytes']/1e6,2),row['max_gap_ms'],row['viewer_px'],row['correct'],row['client_final_ms'])
for arm in sorted(set(r['arm'] for r in loss)):
    for kind in ['normal','last','double']:
        group=[r for r in loss if r['arm']==arm and r['kind']==kind]
        ms=[r['display_ms'] for r in group if r['valid'] and r['display_ms'] is not None]
        print(arm,kind,len(ms),len(group),stats.median(ms) if ms else '-',max(ms,default='-'),sum(r['fast'] for r in group))
