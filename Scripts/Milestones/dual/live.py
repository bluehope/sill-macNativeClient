"""Explicit paired two-Mac trial. The SSH controller must be installed on the client."""
import argparse
import ipaddress
import re
import shlex
import subprocess as sp
import sys
import time
from pathlib import Path

ctl = Path.home() / ".codex/skills/ssh-skills/scripts/sshctl.py"


def perform(alias, folder):
    def control(*args):
        job = sp.run([sys.executable, str(ctl), *args], capture_output=True, text=True, timeout=45)
        if job.returncode:
            raise RuntimeError("SSH operation failed: " + args[0])
        return job.stdout.strip()

    def command(script):
        return control("run", alias, "--", script)

    def displays():
        return command("system_profiler SPDisplaysDataType | grep -E 'Resolution:|Online:'").splitlines()

    def require_idle():
        # Check before staging, then recheck immediately before the client
        # can request any displays. Do not copy or print session details.
        status = command(r"""session=$(ioreg -n Root -d1) || exit 1
if ! echo "$session" | grep -q 'CGSSessionOnConsoleKey"=Yes' ||
   echo "$session" | grep -q 'CGSSessionScreenIsLocked"=Yes'; then echo locked
else
    displays=$(system_profiler SPDisplaysDataType) || exit 1
    sockets=$(/usr/sbin/lsof -nP -iTCP -sTCP:ESTABLISHED) || exit 1
    if echo "$sockets" | grep -Eiq '^((Sill|ProbeHost|TailRemot|screensha|JumpDesk)|.*:(5900|74[0-9][0-9])[- ])' ||
       echo "$displays" | grep -Eiq 'Jump|Sill'; then echo busy
    else echo ok; fi
fi""")
        if status != "ok":
            raise RuntimeError("Studio locked or unavailable" if status == "locked"
                               else "Concurrent connection or unknown state")

    require_idle()
    original = displays()
    if not original or len(original) != 2:
        raise RuntimeError("Expected one existing active display")
    print("before", original, flush=True)
    address = str(ipaddress.ip_address(command('echo "$SSH_CONNECTION" | cut -d" " -f3')))
    if not ipaddress.ip_address(address).is_private and not ipaddress.ip_address(address) in ipaddress.ip_network("100.64.0.0/10"):
        raise RuntimeError("Expected the paired private network")
    root = command('umask 077; mktemp -d "$HOME/Library/Caches/SillTrial7479.XXXXXXXX"')
    if not re.fullmatch(r'/Users/[a-zA-Z0-9._-]+/Library/Caches/SillTrial7479\.[a-zA-Z0-9]+', root):
        raise ValueError("Invalid temporary directory")
    prefix = "cd " + shlex.quote(root) + " || exit 1; "
    print("staging", Path(root).name, flush=True)
    try:
        for name in ["SillHost", "Trial.command"]:
            control("copy", alias, str(folder / "stage" / name), root + "/" + name)
        result = command(prefix + """chmod 700 SillHost Trial.command
if ioreg -n Root -d1 | grep -q 'CGSSessionScreenIsLocked"=Yes'; then echo locked
else open -g ./Trial.command && echo started; fi""")
        if result != "started":
            raise RuntimeError("Studio locked or unavailable")
        response = command(prefix + """for i in {1..80}; do
if test -s refused; then cat refused; break; fi
if test -s once; then cat once && unlink once; break; fi
if test -e finished; then echo ended; break; fi
sleep 0.2
done""")
        if not re.fullmatch("[0-9]{12}", response):
            raise RuntimeError("Studio " + (response if response in ("busy", "locked", "ended") else "unavailable"))
        # A new connection since launching the CLI aborts before any request for a display.
        require_idle()
        sp.run([str(folder / "Probe")], input=address + "\n" + response + "\n",
               text=True, check=True, timeout=80)
    finally:
        status = command(prefix + """touch stop
for i in {1..60}; do
if test -f finished || test -f refused || test ! -e started; then echo stopped; break; fi
sleep 0.2
done""")
        if status != "stopped":
            raise RuntimeError("Check the isolated host and its automatic timeout")
        for _ in range(8):
            time.sleep(1)
            after = displays()
            if after == original:
                break
        print("after", after, flush=True)
        if original != after:
            raise RuntimeError("Display modes have not returned to the original configuration")
        command(prefix + 'rm -f SillHost Trial.command started finished refused stop once once.tmp pid host.log; cd ..; rmdir ' + shlex.quote(root))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--temporary-dual-on-idle-studio", required=True)
    parser.add_argument("folder", type=Path)
    args = parser.parse_args()
    if not re.fullmatch("[a-zA-Z0-9][a-zA-Z0-9.-]+", args.temporary_dual_on_idle_studio):
        parser.error("Use a configured host alias")
    perform(args.temporary_dual_on_idle_studio, args.folder.resolve())
