"""Transport-only cohort; macOS display refresh is unreliable in a locked session."""
import csv
import math
import sys
from pathlib import Path

viewer, studio, prefix = sys.argv[1:]
ack = {}
for line in Path(studio).read_text().splitlines():
    p = line.split()
    if p[:2] == ["VideoLab","ack"]:
        ack[p[2]]=tuple(map(int,p[3:]))
events, arms, rows = {},{},[]
for line in Path(viewer).read_text().splitlines():
    p=line.split()
    if len(p)<2: continue
    if p[0]=="event" and len(p)>=4:
        events[p[2],p[3]]=float(p[1])
        if p[2]=="config" and p[3].startswith(prefix): arms[p[3]]=p[4:]
    if p[0] in ("incoming","rejected","frame","detail","settings","color","size","retry","overlay"):
        rows.append((float(p[1]),p[0],p[2:]))
def p95(seq):
    return round(sorted(seq)[math.ceil(.95*len(seq))-1],2) if seq else ""
out=csv.writer(sys.stdout)
out.writerow("id transport_valid received_fps accepted_fps rejected received_Mbps ack95_ms ack_fraction max_gap_ms gaps_gt150 coalesced idle_patch_kB overlay_ms final_reference".split())
for tag,(color,text,control,delay) in arms.items():
    if not all((k,tag) in events for k in ["begin","end","idle","save"]): continue
    t,e,idle,save=(events[k,tag] for k in ("begin","end","idle","save"))
    span=e-t
    sample=[row for row in rows if t<=row[0]<e]
    def match(k,expected):
        history=[v for a,b,v in rows if b==k and a<=t]
        return history and history[-1]==expected and all(v==expected for a,b,v in sample if b==k)
    accepted=[(a,c) for a,b,c in sample if b=="frame"]
    received=[int(c[1]) for a,b,c in sample if b=="incoming"]
    receipts=[ack[c[0]] for a,c in accepted if c[0] in ack]
    fraction=len(receipts)/max(1,len(accepted))
    valid=(abs(span-3)<.1 and fraction>=.9 and receipts and all(str(r[-1])==control for r in receipts)
        and match("size",["5120","2880"]) and match("settings",["2.0","40000000","60"]) and match("color",[color])
        and not any(b=="retry" for a,b,c in sample))
    gaps=[t]+[a for a,c in accepted]+[e]
    gaps=[(b-a)*1000 for a,b in zip(gaps,gaps[1:])]
    post=[r for r in rows if idle<=r[0]<save]
    shown=[a for a,b,c in post if b=="overlay"]
    kb=sum(int(c[1]) for a,b,c in post if b=="detail")/1000
    out.writerow([tag,int(bool(valid)),round(len(received)/span,2) if received else "",
                  round(len(accepted)/span,2),sum(b=="rejected" for a,b,c in sample) if received else "",
                  round(sum(received)*8/span/1e6,2) if received else "",
                  p95([r[0]/1000 for r in receipts]),round(fraction,3),round(max(gaps),1),sum(v>150 for v in gaps),
                  receipts[-1][1]-receipts[0][1] if receipts else "",round(kb,2),
                  round((shown[-1]-idle)*1000) if shown else "",int(Path("raw",tag+".ref").exists())])
