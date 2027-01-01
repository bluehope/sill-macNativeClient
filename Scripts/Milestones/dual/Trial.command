#!/bin/bash
# Only in a fresh, private temporary directory on the test Mac.
set -eu
umask 077
cd "$(dirname "$0")"
[[ ! -e started && ! -e once ]] || exit 2
touch started
if ioreg -n Root -d1 | grep -q 'CGSSessionScreenIsLocked"=Yes'; then echo locked > refused; exit 2; fi
if /usr/sbin/lsof -nP -iTCP:7479 -sTCP:LISTEN -t >/dev/null ||
   /usr/sbin/lsof -nP -iTCP -sTCP:ESTABLISHED | grep -Eiq '^((Sill|ProbeHost|TailRemot|screensha|JumpDesk)|.*:(5900|74[0-9][0-9])[- ])' ||
   system_profiler SPDisplaysDataType | grep -Eiq 'Jump|Sill'; then
    echo busy > refused
    exit 2
fi
export SILL_WATCH_WINDOW_SIZE=1 SILL_FAST_DRAIN=1 SILL_FINAL_KEY=1 SILL_MAC_SURFACES=1 SILL_MAC_VIDEO_LAB=1
mkfifo output
awk '
/Pair with / {
    sub(/^.*Pair with /,""); sub(/ or .*/,""); gsub(/ /,"")
    if (!saved && length($0)==12 && $0 ~ /^[0-9]+$/) {
        print $0 >"once.tmp"; close("once.tmp"); system("mv once.tmp once"); saved=1
    }
    next
}
/^Virtual Desktop:|^Headless display|^Displays: making|^Screen Recording|^Accessibility|^Capture:|^Encoder / {
    print substr($0,1,140); fflush()
}' <output >host.log &
reader=$!
./SillHost --pairing --remote=7479 --name="Sill 7479 Trial" --virtual-desktop=device \
    --virtual-desktop-only-while-shown --no-clipboard --no-files --no-device-shortcuts >output 2>&1 &
host=$!
finish() {
    trap - EXIT HUP INT TERM
    kill -TERM "$host" 2>/dev/null || true
    wait "$host" || true
    wait "$reader" || true
    rm -f once.tmp once output
    touch finished
}
trap finish EXIT HUP INT TERM
echo "$host" > pid
caffeinate -di -w "$host" -t 105 &
for ((i=0; i<400; i++)); do
    if [[ -e stop ]] || ! kill -0 "$host" 2>/dev/null; then break; fi
    sleep 0.25
done
