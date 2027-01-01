"""Bracket real gaps by two received tokens. Clip-boundary gaps remain unclassified."""
import csv
import sys
from pathlib import Path


def gaps(viewer,host,minimum=.5):
    sends={}
    stages=[]
    for line in host:
        p=line.split()
        if p[:2]!=["VideoLab","trace"]: continue
        stage,t,idx,key=p[2],float(p[3]),int(p[4]),p[5]
        if stage=="send": sends[key]=t,idx>>24
        stages.append((stage,t,idx>>24))
    tag=prev=None
    for line in viewer:
        p=line.split()
        if p[:1]==["event"] and len(p)>3:
            if p[2]=="begin": tag=p[3]; prev=None
            if p[2]=="end": tag=prev=None
        if not tag or p[:1]!=["frame"]: continue
        t,key=float(p[1]),p[2]
        if prev and t-prev[0]>=minimum:
            dt=t-prev[0]
            if key not in sends or prev[1] not in sends or sends[key][1]!=sends[prev[1]][1]:
                yield [tag,round(dt*1000,2),"","","","","","","unmatched"]
            else:
                before,g=sends[prev[1]]
                after=sends[key][0]
                within=[k for k,tick,gen in stages if before<tick<after and gen==g]
                yield [tag,round(dt*1000,2),round((after-before)*1000,2),
                       *[within.count(k) for k in ("capture","superseded","drop","waitKey","retry")],
                       "paired"]
        prev=t,key


if __name__=="__main__":
    writer=csv.writer(sys.stdout)
    writer.writerow(["segment","viewer_gap_ms","send_gap_ms","captures","superseded","dropped","wait_key","reencode","status"])
    for name in sys.argv[1:]:
        root=Path(name)
        writer.writerows(gaps(root.with_suffix(".log").read_text().splitlines(),
                              root.with_name(root.name+"-host.log").read_text().splitlines()))
