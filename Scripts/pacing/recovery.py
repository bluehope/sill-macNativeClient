"""Print loopback recipes or inspect existing logs. Never launches the pacing harness."""
import argparse
import json
import re
import shlex
from pathlib import Path

# Seconds on the relay clock. The host's still window uses its own start.
CASES = {"control": [], "single": [3], "repeated": [3, 6], "quiet": [3]}
CLOCK = r"(\d\d):(\d\d):(\d\d)\.(\d{3})"
RATE = re.compile(CLOCK + r" relay: downlink ([\d.]+) Mbit/s")
SAMPLE = re.compile(CLOCK + r" dev:\s+(\d+) fps\s+age\s+(\S+).*? keys (\d+)\s+newest ([\d.]+)")
STILL = re.compile(r"\S+ " + CLOCK + r" Still: for ([\d.]+) s after the frame of ([\d.]+)")


def recipe(case):
    args = ["DEVICES=1", "DOOR=Remote", "RELAY=bottleneck", "python3", "-B",
            "Scripts/pacing/run.py", "brief-" + case, "new", "12",
            "--fps", "60", "--kf", "180000", "--delta", "12000"]
    if case == "quiet":
        args += ["--still-at", "3.5:6"]
    args += ["--", "--rate-mbps", "25", "--delay-ms", "10", "--queue-bytes", "131072"]
    if CASES[case]:
        args += ["--rate-at", ",".join(f"{t}:1,{t + .75}:25" for t in CASES[case])]
    return shlex.join(args + ["--"])


def rows(pattern, text):
    for line in text.splitlines():
        m = pattern.match(line)
        if m:
            h, minute, s, ms = map(int, m.groups()[:4])
            yield ((h * 60 + minute) * 60 + s) * 1000 + ms, m.groups()[4:]


def report(case, device, relay, host):
    if sum(line.endswith("dev: closed (done)") for line in device.splitlines()) != 1:
        raise ValueError("expected one complete device session")
    rates = list(rows(RATE, relay))
    if [float(fields[0]) for _, fields in rates] != [25] + [1, 25] * len(CASES[case]):
        raise ValueError("incomplete or unexpected relay schedule")
    origin = rates[0][0]

    def delta(t):
        # A short session can straddle midnight. Reject unrelated log epochs.
        ms = (t - origin + 43200000) % 86400000 - 43200000
        if not -1000 <= ms <= 60000:
            raise ValueError("timestamps outside the run")
        return ms

    changes = [delta(t) for t, _ in rates]
    samples = [(delta(t), int(fps), age, int(keys), float(stamp))
               for t, (fps, age, keys, stamp) in rows(SAMPLE, device)]
    if len(samples) != sum(" fps  age " in line for line in device.splitlines()):
        raise ValueError("unrecognized device summary")
    for times in (changes, [s[0] for s in samples]):
        if any(a >= b for a, b in zip(times, times[1:])):
            raise ValueError("unexpected log order")
    if not samples or samples[-1][0] <= changes[-1] or not any(s[1] for s in samples):
        raise ValueError("missing device coverage")
    waits = []
    for i in range(2, len(changes), 2):
        back = changes[i]
        stop = changes[i + 1] if i + 1 < len(changes) else samples[-1][0] + 1
        # Each median describes the preceding sample window. Exclude a
        # straddling window and never borrow a recovery from a later dip.
        waits.append(next((t - back for prev, (t, fps, age, _, _) in zip(samples, samples[1:])
                           if prev[0] >= back and t < stop and fps and age != "–"
                           and 0 <= int(age.split("/")[0]) <= 45), None))

    spells = list(rows(STILL, host))
    if len(spells) != int(case == "quiet"):
        raise ValueError("unexpected number of still windows")
    seen = wait = None
    if spells:
        start, (duration, stamp) = spells[0]
        start = delta(start)
        end = start + round(float(duration) * 1000)
        if float(stamp) <= 0 or end - start != 6000 or samples[-1][0] < end:
            raise ValueError("incomplete still window")
        observations = [(t, newest) for t, _, _, _, newest in samples if start <= t < end]
        if not observations:
            raise ValueError("no observations during still window")
        wait = next((t - start for t, newest in observations if newest >= float(stamp)), None)
        seen = int(wait is not None)
    return dict(scenario=case, keyframes=sum(s[3] for s in samples), recovery_ms=waits,
                unobserved=len(waits) - sum(t is not None for t in waits),
                recovery_max_ms=max(waits) if waits and None not in waits else None,
                final_seen=seen, final_observation_ms=wait)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("case", choices=CASES)
    parser.add_argument("--logs", type=Path, help="directory with brief-CASE logs")
    args = parser.parse_args()
    if args.logs is None:
        print(recipe(args.case))
    else:
        try:
            logs = [(args.logs / f"brief-{args.case}.{suffix}").read_text(encoding="utf-8")
                    for suffix in ("device.txt", "relay.txt", "host.log")]
            print(json.dumps(report(args.case, *logs), allow_nan=False))
        except (ValueError, OSError) as error:
            parser.error(str(error))
