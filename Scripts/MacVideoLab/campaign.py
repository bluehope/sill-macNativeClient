"""Run from the probe folder with the Studio SSH alias and the current log name."""
import os
from pathlib import Path
import re
import subprocess
import sys
import time

host, log, run, order = sys.argv[1:]
assert run.isalnum()
modes = {
    "A":"420-8 0 0 0", "B":"422-10 0 0 0", "C":"444-8 0 0 0", "D":"444-10 0 0 0",
    "P":"444-8 1 0 0", "F":"444-8 0 1 0", "G":"444-8 1 1 0",
    "Z":"444-8 1 1 -35",
    "X":"444-8 1 0 35", "Y":"444-8 1 1 35",
}
def stage(value):
    Path("next").write_text(value)
    os.replace("next","in")

def fixture(value):
    assert re.fullmatch("[a-zA-Z0-9]+",value)
    subprocess.run(["ssh","-x","-o","BatchMode=yes","-o","ConnectTimeout=4",host,
                    f'cd "$HOME/Library/Caches/SillVideo-7475" && echo {value} > next && mv next signal'],
                   check=True,timeout=6)

for index,letter in enumerate(order):
    tag = run+str(index)+letter
    mode = modes[letter]
    assert not Path(f"raw/{tag}.bgra").exists() and f"config {tag} " not in Path(log).read_text()
    stage("config "+tag+" "+mode)
    time.sleep(.40)
    fixture("runwarm"+tag)
    time.sleep(.75)
    fixture("idlewarm"+tag)
    time.sleep(1.0)
    lines = Path(log).read_text().splitlines()
    def latest(key):
        return next((s.split()[2:] for s in reversed(lines) if s.startswith(key+" ")),[])
    color, size, buf = latest("color"), latest("size"), latest("buffer")
    print(tag, color, size, buf, latest("settings"),flush=True)
    if color != [mode.split()[0]] or size != ["5120","2880"] or buf != size:
        print("EXCLUDE: incorrect or missing color, size or displayed buffer",flush=True)
        continue
    fixture("run"+tag)
    time.sleep(.18)
    stage("begin "+tag)
    time.sleep(3)
    stage("end "+tag)
    fixture("idle"+tag)
    stage("idle "+tag)
    time.sleep(float(os.environ.get("SILL_REST","1.65")))
    stage("save "+tag)
    time.sleep(.18)
    print("saved",tag,Path(f"raw/{tag}.bgra").exists(),Path(f"raw/{tag}.ref").exists(),flush=True)
