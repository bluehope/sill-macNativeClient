"""Compare two saved series, pairing repeats within each condition. No performance runs."""
import argparse
import json
import math
from collections import defaultdict
from pathlib import Path
from statistics import median

# Never compare the same metric at different measurement boundaries.
FIELDS = {
    "arrival": {
        **{f"{kind}_{rank}_ms": ("ms", "lower") for kind in ("age", "gap")
           for rank in ("p50", "p95", "p99", "max")},
        **{k: ("ms", "lower") for k in ("first_frame_ms", "first_key_ms", "tail_ms",
                                        "fresh_tail_ms", "fresh_gap_max_ms")},
        "gaps_over_100ms": ("count", "lower"), "payload_mbps": ("Mbps", "context"),
        "receive_fps": ("fps", "higher"), "keyframes": ("count", "context"),
    },
    "desktop": {
        "renderP95Ms": ("ms", "lower"), "encodeP95Ms": ("ms", "lower"),
        "renderMs": ("ms", "lower"), "encodeMs": ("ms", "lower"),
        "hiddenRefreshes": ("count", "lower"), "softwareHEVCBytes": ("bytes", "context"),
        **{k: ("count", "context") for k in ("refreshes", "skipped", "pixels", "sizeEpochs", "keyframes")},
    },
    "recovery": {
        "recovery_max_ms": ("ms", "lower"), "unobserved": ("count", "lower"),
        "final_observation_ms": ("ms", "lower"), "final_seen": ("flag", "higher"),
        "keyframes": ("count", "context"),
    },
    "picture": {
        "luma_mae": ("levels", "lower"), "rgb_mae": ("levels", "lower"),
        "edge_error_pct": ("%", "lower"), "psnr_db": ("dB", "higher"),
        "block_ssim": ("index", "higher"),
    },
    "display": {
        "buffer_changes_per_s": ("Hz", "higher"), "buffer_gap_p95_ms": ("ms", "lower"),
        "buffer_gap_max_ms": ("ms", "lower"), "input_to_marker_ms": ("ms", "lower"),
        "leading_ms": ("ms", "lower"), "trailing_ms": ("ms", "lower"),
        "gap500": ("count", "lower"), "gap1000": ("count", "lower"),
        "other_size": ("count", "context"), "restart_count": ("count", "context"),
        "dropped_frames": ("count", "lower"), "cpu_pct": ("%", "context"),
        "gpu_pct": ("%", "context"), "rss_mib": ("MiB", "context"),
    },
}
CONDITIONS = ("environment", "geometry", "format", "path", "workload", "protocol")


def identity(row):
    if not isinstance(row, dict):
        raise ValueError("expected a JSON object")
    fields = ("revision", "pair", "scenario", "stage", "state")
    if not all(isinstance(row.get(k), str) and row[k].strip() for k in fields):
        raise ValueError("missing row identity")
    cond = row.get("conditions")
    if not isinstance(cond, dict) or not all(isinstance(cond.get(k), str) and cond[k].strip()
                                             for k in CONDITIONS):
        raise ValueError("incomplete conditions")
    stage, data = row["stage"], row.get("data")
    if stage not in FIELDS or not isinstance(data, dict) or not FIELDS[stage].keys() & data.keys():
        raise ValueError("unrecognized stage or no metrics")
    if data.get("scenario", row["scenario"]) != row["scenario"]:
        raise ValueError("scenario mismatch")
    if stage in ("picture", "desktop"):
        for k in ("width", "height") + (("ticks",) if stage == "desktop" else ()):
            if type(data.get(k)) is not int or data[k] <= 0:
                raise ValueError(f"missing or invalid {k}")
            if k in cond and cond[k] != data[k]:
                raise ValueError(f"conflicting {k}")
            cond = {**cond, k: data[k]}
    if row["state"] not in ("ok", "excluded"):
        raise ValueError("unrecognized state")
    for key in FIELDS[stage]:
        x = data.get(key)
        if x is not None and (type(x) not in (int, float) or not math.isfinite(x)):
            raise ValueError(f"invalid {key}")
    return (row["scenario"], stage, json.dumps(cond, sort_keys=True, allow_nan=False))


def value(row, stage, key):
    if row is None or row["state"] != "ok":
        return None
    data = row["data"]
    if stage == "display" and data.get("polls_lost", 0) != 0:
        return None
    if stage == "picture" and data.get("alignment") != "center":
        return None
    if stage == "arrival" and (data.get("closed") != "done" or data.get("invalid_ages") != 0):
        return None
    return data.get(key)


def compare(rows, base, candidate):
    if base == candidate:
        raise ValueError("choose distinct revisions")
    groups = defaultdict(dict)
    found = set()
    for row in rows:
        key = identity(row)
        rev = row["revision"]
        if rev not in (base, candidate):
            raise ValueError("unexpected revision")
        found.add(rev)
        pair = groups[key].setdefault(row["pair"], {})
        if rev in pair:
            raise ValueError("duplicate observation in pair")
        pair[rev] = row
    if len(found) != 2:
        raise ValueError("need both revisions")
    for (scenario, stage, cond), pairs in sorted(groups.items()):
        for key, (unit, goal) in FIELDS[stage].items():
            if not any(key in r["data"] for p in pairs.values() for r in p.values()):
                continue
            matched = []
            for pair in pairs.values():
                a, b = (value(pair.get(r), stage, key) for r in (base, candidate))
                if a is not None and b is not None:
                    matched.append((a, b))
            result = dict(scenario=scenario, stage=stage, conditions=json.loads(cond),
                          base=base, candidate=candidate, metric=key, unit=unit, goal=goal,
                          matched=len(matched), missing=len(pairs)-len(matched),
                          base_median=None, candidate_median=None, delta=None, direction="unknown")
            if matched:
                diffs = [b - a for a, b in matched]
                delta = median(diffs)
                if min(diffs) < 0 < max(diffs):
                    direction = "mixed"
                elif not delta:
                    direction = "unchanged"
                elif goal == "context":
                    direction = "up" if delta > 0 else "down"
                else:
                    direction = "favorable" if (delta > 0) == (goal == "higher") else "unfavorable"
                result.update(base_median=median(a for a, _ in matched),
                              candidate_median=median(b for _, b in matched),
                              delta=delta, direction=direction)
            yield result


def markdown(records):
    last = None
    for r in records:
        group = (r["scenario"], r["stage"], r["conditions"])
        if group != last:
            print(f'\n### {r["scenario"]} ({r["stage"]})')
            print("\n    " + json.dumps(r["conditions"], sort_keys=True, ensure_ascii=False))
            print("\n| Metric | Unit | Matched | Missing | Base | Candidate | Paired Δ | Direction |")
            print("|---|---|---:|---:|---:|---:|---:|---|")
            last = group
        numbers = ["—" if r[k] is None else f'{r[k]:.6g}'
                   for k in ("base_median", "candidate_median", "delta")]
        cells = [r["metric"], r["unit"], str(r["matched"]), str(r["missing"]), *numbers, r["direction"]]
        print("| " + " | ".join(cells) + " |")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("file", type=Path)
    parser.add_argument("base")
    parser.add_argument("candidate")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    try:
        rows = [json.loads(line) for line in args.file.read_text(encoding="utf-8").splitlines() if line.strip()]
        results = list(compare(rows, args.base, args.candidate))
        if args.json:
            print(json.dumps(results, allow_nan=False, sort_keys=True))
        else:
            print(f"# {args.candidate} compared with {args.base}")
            markdown(results)
    except (ValueError, OSError, TypeError, OverflowError) as error:
        parser.error(str(error))
