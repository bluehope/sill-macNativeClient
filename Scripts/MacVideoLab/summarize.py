"""Join identical opaque frame stamps, never subtract clocks from different Macs."""
import csv
import math
from pathlib import Path
import sys

log,server,series = sys.argv[1:]
acks = {}
for line in Path(server).read_text().splitlines():
    fields = line.split()
    if fields[:2] == ["VideoLab","ack"]:
        acks[fields[2]] = tuple(map(int,fields[3:]))
events, data, runs = {}, [], {}
for line in Path(log).read_text().splitlines():
    f = line.split()
    if not f: continue
    if f[0]=="event" and len(f)>=4:
        events[f[2],f[3]] = float(f[1])
        if f[2]=="config" and f[3].startswith(series):
            runs[f[3]]=f[4:]
    if f[0] in ("incoming","rejected","buffer","frame","detail","overlay","size","color","retry"):
        data.append((float(f[1]),f[0],f[2:]))
def pct(samples):
    return round(sorted(samples)[math.ceil(len(samples)*.95)-1],2) if samples else ""
def errors(v,w):
    return sum(abs(a-b) for i,(a,b) in enumerate(zip(v,w)) if i%4!=3)/(768*256*3)
def crop(tag,ext):
    p = Path("raw")/(tag+"."+ext)
    return p.read_bytes() if p.exists() and p.stat().st_size==768*256*4 else None
refs = [crop(tag,"ref") for tag in runs if crop(tag,"ref")]
ref = refs[0] if refs and all(r==refs[0] for r in refs) else None
flip = False
if ref:
    test = next(crop(t,"bgra") for t in runs if crop(t,"ref"))
    inverted = b"".join(ref[y*3072:(y+1)*3072] for y in reversed(range(256)))
    flip = errors(test,inverted)<errors(test,ref)
    if flip: ref=inverted
print("references",len(refs),"consistent",bool(ref),"flip",flip,file=sys.stderr)
writer = csv.writer(sys.stdout)
writer.writerow("id valid admitted_fps buffer_fps gap95_ms gapmax_ms over150 mbps ack_n age95_ms coalesced tail_ms detail_kB overlay_ms raw_mae composite_mae received_mbps rejected".split())
for tag,(color,text,control,wait) in runs.items():
    if ("save",tag) not in events:
        writer.writerow([tag,"skipped"])
        continue
    t,e,idle,stop = [events[a,tag] for a in ("begin","end","idle","save")]
    span=e-t
    segment = [(a,b,c) for a,b,c in data if t<=a<e]
    frames = [(a,c) for a,b,c in segment if b=="frame"]
    bufs = [a for a,b,c in segment if b=="buffer"]
    matched = [acks[c[0]] for a,c in frames if c[0] in acks]
    valid = (abs(span-3)<.1 and len(bufs)>1 and len(matched)>.9*len(frames)
        and all(str(d[2])==control for d in matched)
        and all(c==["5120","2880"] for a,b,c in segment if b in ("buffer","size"))
        and all(c==[color] for a,b,c in segment if b=="color") and not any(b=="retry" for a,b,c in segment))
    gaps = [(b-a)*1000 for a,b in zip([t]+bufs,bufs+[e])]
    post = [(a,b,c) for a,b,c in data if idle<=a<stop]
    overlays = [a for a,b,c in post if b=="overlay"]
    tail = max([a-idle for a,b,c in post if b=="buffer"] or [0])
    raw = crop(tag,"bgra")
    mae = round(errors(raw,ref),3) if raw and ref else ""
    kb=sum(int(c[1]) for a,b,c in post if b=="detail")/1000
    incoming = [int(c[1]) for a,b,c in segment if b=="incoming"]
    rejected = sum(b=="rejected" for a,b,c in segment)
    writer.writerow([tag,int(valid),round(len(frames)/span,2),round(len(bufs)/span,2),
        pct(gaps),round(max(gaps),2),sum(g>150 for g in gaps),
        round(sum(int(c[1]) for a,b,c in segment if b in ("frame","detail"))*8/span/1e6,2),
        len(matched),pct([d[0]/1000 for d in matched]),
        matched[-1][1]-matched[0][1] if matched else "",round(1000*tail),round(kb,1),
        round((overlays[-1]-idle)*1000) if overlays else "",mae,0 if ref and crop(tag,"ref") else mae,round(sum(incoming)*8/span/1e6,2) if incoming else "",rejected if incoming else ""])
