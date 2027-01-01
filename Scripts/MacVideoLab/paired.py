"""Measure only the isolated 7475 synthetic host. Run from the probe directory."""
import argparse
import os
from pathlib import Path
import subprocess as sp
import sys
import time

scripts=Path(__file__).resolve().parent
parser=argparse.ArgumentParser()
parser.add_argument("host",help="SSH alias of the Studio")
parser.add_argument("address",help="paired VPN address of the Studio")
parser.add_argument("viewer",type=Path,help="path to SillViewer executable")
parser.add_argument("series",help="unique alphanumeric prefix")
parser.add_argument("order",help="campaign arms, for example CFGYZ")
parser.add_argument("--send",action="store_true",help="charge the ACK window at network enqueue")
parser.add_argument("--without-trace",action="store_true",help="keep transport receipts only, no markers")
args=parser.parse_args()
trace=str(int(not args.without_trace))
if not args.series.isalnum() or not args.order or not set(args.order)<=set("ABCDPFGXYZ"):
    parser.error("Invalid series or arm")
if not args.viewer.is_file() or args.host.startswith("-") or "\n" in args.address:
    parser.error("Invalid host or viewer")
tag=args.series
logs=Path("../logs")
out=Path("../evidence")
for folder in (logs,out,Path("raw")): folder.mkdir(exist_ok=True)
log=logs/(tag+".log")
server=logs/(tag+"-host.log")
if log.exists() or server.exists(): sys.exit("Choose a fresh series prefix")
ssh=["ssh","-x","-o","BatchMode=yes","-o","ConnectTimeout=5",args.host]
root='cd "$HOME/Library/Caches/SillVideo-7475" || exit 1; '
def remote(cmd):
    return sp.check_output(ssh+[root+cmd],timeout=10).strip()

# Do not adopt or stop any pre-existing listener. A fresh log belongs to this run.
remote('if /usr/sbin/lsof -t -iTCP:7475 -sTCP:LISTEN >/dev/null; then exit 2; fi; '
       'test ! -e session.log && test ! -e once')
Path("in").write_text("ready")
viewer=None
pid=None
with (logs/(tag+"-fixture.log")).open("x") as fixture, log.open("x") as logstream:
    host=sp.Popen(ssh+[root+f"SILL_LAB_TRACE={trace} SILL_LAB_COUNT_AT_SEND={int(args.send)} /bin/bash synthetic.sh"],
                  stdout=fixture,stderr=sp.STDOUT)
    try:
        for attempt in range(16):
            time.sleep(.5)
            if host.poll() is not None: sys.exit("Test host exited")
            identity=remote('if test -s once; then /usr/sbin/lsof -t -iTCP:7475 -sTCP:LISTEN; fi')
            if identity.isdigit():
                pid=int(identity)
                break
        if pid is None: sys.exit("No new synthetic listener")
        if remote(f'ps -p {pid} -o comm=')!=b"./SillHostLab": sys.exit("Unexpected 7475 process")
        code=remote('cat once && unlink once')
        if len(code)!=12 or not code.isdigit(): sys.exit("No usable lab pairing")
        viewer=sp.Popen([args.viewer.resolve(),"--video-bench","--pair-stdin","--synthetic-document"],
                        stdin=sp.PIPE,stdout=logstream,stderr=sp.STDOUT,env={**os.environ,"SILL_LAB_TRACE":trace})
        viewer.stdin.write(args.address.encode()+b"\n7475\n"+code+b"\n")
        viewer.stdin.close()
        del code
        for attempt in range(30):
            time.sleep(.4)
            if viewer.poll() is not None: sys.exit("Probe ended before warmup")
            if "buffer " in log.read_text(): break
        else: sys.exit("No initial buffer")
        sp.run([sys.executable,scripts/"campaign.py",args.host,log,tag,args.order],check=True,
               timeout=25*len(args.order)+30)
        if viewer.poll() is not None: sys.exit("Probe ended unexpectedly")
    finally:
        if viewer and viewer.poll() is None:
            Path("in").write_text("exit")
            try: viewer.wait(5)
            except sp.TimeoutExpired: viewer.terminate(); viewer.wait(5)
        if pid:
            remote(f'if [ "$(ps -p {pid} -o comm=)" = "./SillHostLab" ] && '
                   f'[ "$(/usr/sbin/lsof -t -iTCP:7475 -sTCP:LISTEN)" = "{pid}" ]; then kill -TERM {pid}; fi')
        try: host.wait(8)
        except sp.TimeoutExpired: host.terminate()
        if pid:
            remote(f'mv session.log {tag}-host.log')
            sp.run(["scp","-q",f"{args.host}:Library/Caches/SillVideo-7475/{tag}-host.log",server],check=True)
with (out/(tag+"-transport.csv")).open("x") as table:
    sp.run([sys.executable,scripts/"transport.py",log,server,tag],stdout=table,check=True)
if args.without_trace: sys.exit(0)
with (out/(tag+"-stages.csv")).open("x") as table:
    result=sp.run([sys.executable,scripts/"framebench.py",log,server],stdout=table)
sys.exit(result.returncode)
