"""Run the opt-in 7479 Fit check or grade a redacted event file offline."""
import argparse
import getpass
import json
import os
from pathlib import Path
import re
import selectors
import subprocess
import sys
import time


def assess(lines):
    rows = []
    for raw in lines:
        line = raw.strip()
        if line.startswith("ended ") or "locked=true" in line:
            raise ValueError("Session ended or locked")
        if re.fullmatch(r"set [0-9]+x[0-9]+", line):
            rows.append({"requested": None, "matched": False})
        if not rows:
            continue
        row = rows[-1]
        view = re.fullmatch(r"viewport (\d+)x(\d+)", line)
        if view:
            row.update(requested=[int(x) for x in view.groups()], matched=False)
        sample = re.fullmatch(r"received (\d+)x(\d+) host=(\d+)x(\d+)@2 shown=true locked=false windows=-?\d+ renderer=1", line)
        if sample and row["requested"]:
            w, h, host_w, host_h = map(int, sample.groups())
            want_w, want_h = row["requested"]
            row.update(received=[w, h], host=[host_w, host_h],
                       matched=(abs(want_w - host_w) <= 1 and abs(want_h - host_h) <= 1
                                and (w, h) == (2 * host_w, 2 * host_h)))
        if line == "fit check complete":
            if len(rows) != 5 or not all(r["matched"] for r in rows):
                raise ValueError("Fit did not settle at all five sizes")
            if len({tuple(r["received"]) for r in rows}) < 2:
                raise ValueError("Display did not change")
            return rows
    raise ValueError("Incomplete fit check")


def collect(app, address):
    # A private stdin pipe keeps the one-time code out of argv, environment and reports.
    if not sys.stdin.isatty() or any(c in address for c in "\n\r"):
        raise ValueError("Interactive terminal and a host name required")
    binary = app.resolve() / "Contents/MacOS/SillViewer"
    if app.name != "Sill Native Milestones.app" or not binary.is_file():
        raise ValueError("Select a built 7479 app")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    identity = subprocess.check_output(["plutil", "-extract", "CFBundleIdentifier", "raw",
                                        str(app / "Contents/Info.plist")], text=True).strip()
    if identity != "io.github.bluehope.sill-native-milestones.viewer":
        raise ValueError("Bundle identifier mismatch")
    running = subprocess.check_output(["ps", "-axo", "command="], text=True)
    if "Sill Native Milestones.app/Contents/MacOS/SillViewer" in running:
        raise ValueError("An existing 7479 Viewer is active")
    code = getpass.getpass("7479 pairing code (empty for saved pairing): ").replace(" ", "")
    if code and not re.fullmatch("[0-9]{12}", code):
        raise ValueError("Expected 12 digits")
    proc = subprocess.Popen([str(binary), "--verify-fit", "--pair-stdin"], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        proc.stdin.write(f"{address}\n7479\n{code}\n".encode())
        proc.stdin.close()
        del code
        with selectors.DefaultSelector() as sel:
            sel.register(proc.stdout, selectors.EVENT_READ)
            end = time.monotonic() + 100
            pending = b""
            while time.monotonic() < end:
                if not sel.select(timeout=1):
                    continue
                data = os.read(proc.stdout.fileno(), 8192)
                if not data:
                    break
                *rows, pending = (pending + data).split(b"\n")
                for row in rows:
                    yield row.decode(errors="replace")
    finally:
        if proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=10)


def main():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--read", type=Path)
    mode.add_argument("--run-7479-fit", metavar="HOST")
    parser.add_argument("--app", type=Path)
    args = parser.parse_args()
    if args.read:
        result = assess(args.read.read_text().splitlines())
    else:
        if not args.app:
            parser.error("--app is required with --run-7479-fit")
        events = collect(args.app, args.run_7479_fit)
        try:
            result = assess(events)
        finally:
            events.close()
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
