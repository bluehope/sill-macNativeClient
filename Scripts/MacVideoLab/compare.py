"""Summarize a complete counterbalanced ABBA run. No pooling of individual frames."""
import csv
import statistics
import sys
from pathlib import Path

root=Path(sys.argv[1])
arms="CFGYZ"
runs=[("E1",arms,"encode"),("N1",arms[::-1],"send"),
      ("N2",arms,"send"),("E2",arms[::-1],"encode")]

def rows(name,kind):
    with (root/f"{name}-{kind}.csv").open() as file:
        return {row["id"]:row for row in csv.DictReader(file)}

groups={}
for name,order,method in runs:
    traces=rows(name,"stages")
    transport=rows(name,"transport")
    for index,arm in enumerate(order):
        key=f"{name}{index}{arm}"
        t=traces.get(key,{})
        v=transport.get(key,{})
        if t.get("trace_ok")!="1" or v.get("transport_valid")!="1" or t.get("accounting")!=method:
            print("exclude",key,file=sys.stderr)
            continue
        groups.setdefault((arm,method),[]).append({**v,**t})

fields="accepted_fps received_Mbps max_gap_ms gaps_gt150 send_processed95 receive_admit95".split()
writer=csv.writer(sys.stdout)
writer.writerow(["arm","accounting","n","buffer_valid",*fields])
for arm in arms:
    for method in ("encode","send"):
        a=groups.get((arm,method),[])
        writer.writerow([arm,method,len(a),sum(int(r["buffer_ok"]) for r in a),
                         *[round(statistics.median(float(r[f]) for r in a),2) if a else "" for f in fields]])
if sum(map(len,groups.values()))!=20: sys.exit(2)
