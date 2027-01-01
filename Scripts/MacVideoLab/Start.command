#!/bin/bash
set -eu
cd "$HOME/Library/Caches/SillVideo-7475"
umask 077
test ! -s host.pid || ! kill -0 "$(cat host.pid)" 2>/dev/null || exit 1
rm -f once once.tmp
export SILL_MAC_VIDEO_LAB=1 SILL_LAB_METRICS=1
echo idle > signal
open -g ./SillRows7475.app
sleep 1
( exec ./SillHost --pairing --remote=7475 --name="Sill 7475 Lab" --no-clipboard --no-files --no-device-shortcuts "Sill 7475 Rows" ) 2>&1 | /usr/bin/awk '
/Pair with [0-9]+ [0-9]+ [0-9]+ or/ {
 sub(/^.*Pair with /,""); sub(/ or .*/,""); gsub(/ /,"")
 if(length($0)==12){print $0 >"once.tmp";close("once.tmp");system("mv once.tmp once")};next
}
/^VideoLab / {print $0 >>"session.log";close("session.log")}
/permission|Screen Recording|Accessibility|No window|[Rr]efused|[Ff]ailed/ {print "host warning " NR >>"session.log";close("session.log")}
' &
sleep 1
lsof -t -iTCP:7475 -sTCP:LISTEN > host.pid || :
wait
rm -f once once.tmp
