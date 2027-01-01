#!/bin/bash
# Opt-in. Real VideoToolbox, simulated displays and test input on loopback.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ $# != 1 || ! -x "$1" ]]; then echo "Pass the full path of the 7479 SillHost" >&2; exit 2; fi
export SILL_VIEWER_TEST_HOST="$1" SILL_VIEWER_TEST_RETINA=1 SILL_VIEWER_TEST_HARDWARE=1
mkdir -p .build
run=$(mktemp -d "$PWD/.build/hw-XXXXXXXX")
echo "Evidence $run"
shasum -a 256 "$1" Tests/MacViewerTests/StreamTests.swift > "$run/inputs"
for mode in fit1 colors fit2 prolonged; do
    export SILL_VIEWER_TEST_COLORS=0 SILL_VIEWER_TEST_FEEDBACK=0 SILL_VIEWER_TEST_LONG=0
    if [[ $mode == prolonged ]]; then export SILL_VIEWER_TEST_LONG=1; fi
    if [[ $mode == colors ]]; then export SILL_VIEWER_TEST_COLORS=1 SILL_VIEWER_TEST_FEEDBACK=1; fi
    log="$run/$mode.log"
    swift test -j 2 --filter StreamTests.testPreconfiguredDesktop > "$log" 2>&1 || { tail -15 "$log"; exit 1; }
    if grep -Eq 'giving up on this session|software encoder|Test Case .* skipped' "$log"; then exit 1; fi
    grep -Fq 'Decoded test desktop 5120x2880' "$log"
    if [[ $mode == colors ]]; then
        for color in 420-8 422-10 444-8 444-10; do grep -Fq "5K mode decoded $color" "$log"; done
        grep -Fq '5K settled detail received' "$log"
        grep -Eq 'Feedback refs=[1-9][0-9]* misses=1 full=[2-9][0-9]* receipts=[1-9][0-9]* qoe=[1-9][0-9]*' "$log"
    elif [[ $mode == prolonged ]]; then
        grep -Eq 'Recovery steps request=1 reselect=1 (sent=1 limited=1|sent=2 limited=0) ' "$log"
        grep -Eq 'Long silence 5K restored retries=1 pairs=1 keys=[12] ' "$log"
    else
        for size in 1920x954 3840x2160 2400x1664 3840x1908; do grep -Fq "Decoded test desktop $size" "$log"; done
    fi
    echo "$mode PASS" | tee -a "$run/results"
done
shasum -a 256 -cq "$run/inputs"
