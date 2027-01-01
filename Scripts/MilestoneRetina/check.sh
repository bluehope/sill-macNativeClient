#!/bin/bash
# Run only the synthetic Retina variant. The production Host never gets the
# software-capture override or its test environment. No installed apps or TCC.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build
out=$(mktemp -d "$PWD/.build/retina-XXXXXXXX")
echo "Evidence $out"
mkdir -p "$out/src/Tests/checks"
cp Package.swift "$out/src/"
cp -R Sources "$out/src/"
cp -R Tests/MacViewerTests "$out/src/Tests/"
cp -R Tests/checks/capture-scale "$out/src/Tests/checks/"
cp Tests/checks/common.sh "$out/src/Tests/checks/"
cp Scripts/MilestoneRetina/*.patch "$out/"
printf '%s\n' "${1:-stress}" > "$out/mode"
if [[ ${1:-stress} != geometry && ${1:-stress} != stress ]]; then exit 2; fi
(
    cd "$out/src"
    # Do not apply to the enclosing worktree.
    patch --batch -p1 < "$out/software-retina.patch" > "$out/applied.log"
    if [[ ${1:-stress} == geometry ]]; then
        patch --batch -p1 < "$out/geometry.patch" >> "$out/applied.log"
    fi
    for backup in Sources/SillHost/*.swift.orig Tests/MacViewerTests/*.swift.orig Tests/checks/capture-scale/*.swift.orig; do
        if [[ -f "$backup" ]]; then mv "$backup" "$out/"; fi
    done
    Tests/checks/capture-scale/run.sh > "$out/policy.log" 2>&1
    swift build -c release -j "${SILL_BUILD_JOBS:-2}" --product SillHost > "$out/build.log" 2>&1
    export SILL_VIEWER_TEST_HOST="$PWD/.build/release/SillHost"
    unset SILL_VIEWER_TEST_HARDWARE SILL_VIEWER_TEST_COLORS
    export SILL_VIEWER_TEST_RETINA=1
    swift test -j "${SILL_BUILD_JOBS:-2}" --filter StreamTests.testPreconfiguredDesktop > "$out/loop.log" 2>&1
    for size in 5120x2880 3840x2160 2400x1664 3840x1908; do
        grep -Fq "Decoded test desktop $size" "$out/loop.log"
    done
    if grep -q 'giving up on this session' "$out/loop.log"; then echo 'Watchdog fired'; exit 1; fi
    shasum -a 256 "$SILL_VIEWER_TEST_HOST" "$out/"*.patch "$out/loop.log" > "$out/sha256"
)
grep 'Decoded test desktop' "$out/loop.log"
echo 'Retina PASS'
