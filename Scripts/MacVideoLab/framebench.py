"""Join frame events. Host and viewer monotonic times must NEVER be subtracted."""
import argparse
import collections
import csv
import math
import sys
from pathlib import Path


def p95(values):
    return round(sorted(values)[math.ceil(len(values)*.95)-1], 2) if values else ""


def summarize(host, viewer):
    captures, submits, encoded, sent, processed = {}, {}, {}, {}, {}
    phases, policy, timeline = {}, {}, []
    for line in host:
        p = line.split()
        if p[:2] == ["VideoLab", "accounting"]:
            policy[int(p[2])] = p[3]
        if p[:2] != ["VideoLab", "trace"]:
            continue
        _, _, stage, tick, idx, stamp, val = p
        t, i = float(tick), int(idx)
        timeline.append((t, stage, i))
        if stage == "capture":
            if i in captures:
                raise ValueError("duplicate capture ID: use one host log per process")
            captures[i] = t
        elif stage in ("submit", "retry"):
            submits[i, val] = t
        elif stage == "encoded":
            if stamp in encoded:
                raise ValueError("duplicate frame timestamp")
            encoded[stamp] = (i, t, submits.get((i, val)))
        elif stage == "send":
            sent[stamp] = t
        elif stage == "processed":
            processed[stamp] = t

    events, arms, data, received, accepted = {}, {}, [], {}, {}
    for line in viewer:
        p = line.split()
        if len(p)<2 or p[0] not in ("event","incoming","frame","marked","locked","pollGap","retry","rejected"):
            continue
        k, t = p[0], float(p[1])
        data.append((t,k,p[2:]))
        if k == "event" and len(p)>=4:
            events[p[2],p[3]]=t
            if p[2]=="config":
                arms[p[3]]=p[4:]
        if k == "incoming":
            received[p[2]]=t
        if k == "frame":
            accepted[p[2]]=t
    for tag, config in arms.items():
        if ("begin",tag) not in events or ("end",tag) not in events:
            yield dict(id=tag, trace_ok=0, reason="incomplete")
            continue
        start, end = (events[a,tag] for a in ("begin","end"))
        window=[(t,k,p) for t,k,p in data if start<=t<end]
        incoming=[p[0] for t,k,p in window if k=="incoming"]
        matched=[s for s in incoming if s in sent and s in encoded and s in processed
                 and encoded[s][0] in captures and encoded[s][2] is not None]
        if not matched:
            yield dict(id=tag,trace_ok=0,reason="no-matched-frame")
            continue
        by_id=collections.defaultdict(list)
        for s,(i,_,_) in encoded.items():
            if s in accepted:
                by_id[i].append(s)
        observed=[]
        seen=set()
        for t,k,p in window:
            if k!="marked" or int(p[0]) in seen: continue
            i=int(p[0])
            candidates=[s for s in by_id[i] if accepted[s]<=t]
            if len(candidates)==1:
                observed.append((t,candidates[0]))
                seen.add(i)
        dt=end-start
        gen={encoded[s][0]>>24 for s in matched}
        # Restrict host counts to the span between the first and last matching
        # send. Never assume both three-second windows start at the same time.
        first=min(sent[s] for s in matched)
        last=max(sent[s] for s in matched)
        host_counts=collections.Counter(k for t,k,i in timeline if first<=t<=last and (i>>24) in gen)
        lock=[p[0] for t,k,p in data if k=="locked" and t<=start]
        locked=not lock or lock[-1]!="false" or any(k=="locked" and p[0]!="false" for _,k,p in window)
        bad_poll=sum(k=="pollGap" for _,k,p in window)
        stalls=[start]+[t for t,s in observed]+[end]
        ok=(len(matched)/len(incoming)>=.90 and len(gen)==1 and gen.issubset(policy)
            and abs(dt-3)<.1 and not any(k=="retry" for t,k,p in window))
        yield dict(id=tag,trace_ok=int(ok),reason="" if ok else "join-or-generation-or-duration",
            accounting="/".join(sorted({policy.get(g,"unknown") for g in gen})),
            incoming=len(incoming),matched=len(matched),
            capture_to_submit95=p95([(encoded[s][2]-captures[encoded[s][0]])*1000 for s in matched
                                     if encoded[s][2]-captures[encoded[s][0]]>=0]),
            encode95=p95([(encoded[s][1]-encoded[s][2])*1000 for s in matched]),
            queue95=p95([(sent[s]-encoded[s][1])*1000 for s in matched]),
            send_processed95=p95([(processed[s]-sent[s])*1000 for s in matched]),
            receive_admit95=p95([(accepted[s]-received[s])*1000 for s in matched if s in accepted]),
            host_span_ms=round((last-first)*1000,2),drops=host_counts["drop"],wait_key=host_counts["waitKey"],
            superseded=host_counts["superseded"],reencoded=host_counts["retry"],
            locked=int(locked),poll_gaps=bad_poll,observed=len(observed),
            buffer_ok=int(ok and not locked and not bad_poll and len(observed)>=2),
            observed_fps=round(len(observed)/dt,2),
            admit_buffer95=p95([(t-accepted[s])*1000 for t,s in observed]),
            max_buffer_gap_ms=round(1000*max(b-a for a,b in zip(stalls,stalls[1:])),2) if observed else "")


if __name__ == "__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("viewer",type=Path)
    parser.add_argument("host",type=Path)
    args=parser.parse_args()
    rows=list(summarize(args.host.read_text().splitlines(),args.viewer.read_text().splitlines()))
    if not rows: sys.exit("No benchmark arms found")
    writer=csv.DictWriter(sys.stdout,fieldnames=list(dict.fromkeys(k for row in rows for k in row)))
    writer.writeheader()
    writer.writerows(rows)
    if not all(r["trace_ok"] for r in rows): sys.exit(2)
