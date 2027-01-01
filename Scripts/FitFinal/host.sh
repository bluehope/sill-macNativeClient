#!/bin/bash
set -eu
cd "$HOME/Library/Caches/SillFit7478"
umask 077
flags=()
tag=$(cat trial)
[[ $tag =~ ^(base|early|fit|tail|tuned)(step|drag|grid|loss)[0-9]+$ ]] || exit 2
export SILL_WATCH_WINDOW_SIZE=0 SILL_COALESCE_RESIZE=0 SILL_FINAL_KEY=0 SILL_FAST_DRAIN=0 SILL_LAB_FINAL_LOSS=0
case "$tag" in
    early*|fit*|tail*|tuned*) export SILL_WATCH_WINDOW_SIZE=1 SILL_FAST_DRAIN=1 ;;
esac
case "$tag" in
    fit*|tail*|tuned*) export SILL_COALESCE_RESIZE=1 SILL_FINAL_KEY=1 ;;
esac
if [[ $tag == *loss* ]]; then
    export SILL_LAB_FINAL_LOSS=1
else
    flags=(--virtual-desktop=device --virtual-desktop-only-while-shown)
fi
if /usr/sbin/lsof -t -iTCP:7478 -sTCP:LISTEN >/dev/null; then exit 1; fi
rm -f once once.tmp loseLast loseKey
trap 'rm -f once once.tmp loseLast loseKey' EXIT
./ProbeHost --pairing --remote=7478 --name="Sill 7478 Trial" --no-clipboard --no-files --no-device-shortcuts ${flags[@]+"${flags[@]}"} 2>&1 | /usr/bin/awk '
/Pair with / {
 sub(/^.*Pair with /,""); sub(/ or .*/,""); gsub(/ /,"")
 if(length($0)==12 && $0 ~ /^[0-9]+$/){print $0 >"once.tmp";close("once.tmp");system("mv once.tmp once")};next
}
/^FitLab / {print;fflush();next}
/^VideoLab / {print;fflush();next}
/^Window fit:|^Streaming the whole|^Fit:|^Encoder |^Capture:|^Desktop:|^Virtual Desktop:|^Screen Recording|^Accessibility|^Headless display|^Displays: making|[Pp]ermission|[Ff]ailed to|[Rr]efused/ {print substr($0,1,155);fflush()}
'
