#!/bin/bash
# Run on the Studio. A synthetic test host never captures or controls a real screen.
set -eu
cd "$HOME/Library/Caches/SillVideo-7475"
umask 077
if /usr/sbin/lsof -t -iTCP:7475 -sTCP:LISTEN >/dev/null; then exit 1; fi
rm -f once once.tmp
echo idle > signal
export SILL_LAB_TRACE="${SILL_LAB_TRACE:-1}" SILL_LAB_COUNT_AT_SEND="${SILL_LAB_COUNT_AT_SEND:-0}"
export SILL_MAC_VIDEO_LAB=1 SILL_LAB_METRICS=1 SILL_LAB_ROWS=1
export SILL_TEST_NO_ROUTER=1 SILL_TEST_NO_SCREEN=1 SILL_TEST_LOCK_IGNORE_MAC=1
export SILL_TEST_DISPLAYS='Fixture:2560x1440@2:60:0,0'
./SillHostLab --synthetic --pairing --remote=7475 --name="Sill Document 7475" \
 --no-clipboard --no-files --no-device-shortcuts 2>&1 | /usr/bin/awk '
/Pair with / {
 sub(/^.*Pair with /,""); sub(/ or .*/,""); gsub(/ /,"")
 if(length($0)==12 && $0 ~ /^[0-9]+$/){print $0 >"once.tmp";close("once.tmp");system("mv once.tmp once")};next
}
/^VideoLab / {print $0 >>"session.log";fflush("session.log");next}
/^SILL_TEST_DISPLAYS|^Streaming |^Synthetic|Failed to|failed to|^Encoder / {print substr($0,1,150);fflush()}
'
rm -f once once.tmp
