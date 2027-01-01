#!/bin/bash
# Full local gate. Serial by design, since an encoder watchdog is part of the measurement.
set -euo pipefail
cd "$(dirname "$0")/.."
export SILL_BUILD_JOBS="${SILL_BUILD_JOBS:-2}"
case ${1:-local} in
    local) options=() ;;
    release|hardware|retina) options=(--release) ;;
    *) echo 'usage: Scripts/run-mac-milestones.sh [local|release|hardware|retina]' >&2; exit 2 ;;
esac
echo '[1/3] Fit grading'
python3 -B Scripts/MilestoneRetina/test_fit.py
echo '[2/3] Viewer, synthetic pairing, lock, services, packet replay and policy'
if [[ ${1:-local} == local ]]; then
    bash Scripts/Milestones/check.sh
else
    mkdir -p .build
    log=$(mktemp "$PWD/.build/mac-gate-XXXXXXXX")
    bash Scripts/Milestones/check.sh "${options[@]}" | tee "$log"
    run=$(sed -n 's/^Evidence //p' "$log" | head -1)
    test -n "$run"
    export SILL_VIEWER_TEST_HOST="$run/release/Studio/SillHost"
    test -x "$SILL_VIEWER_TEST_HOST"
    echo 'Testing the packaged Host'
    swift test -j "$SILL_BUILD_JOBS" --filter MacViewerTests > "$run/mac-release.log" 2>&1
    grep -q 'Synthetic locked session 40/40 ordered, off-console 0/40' "$run/mac-release.log"
    grep -q 'testRoutingOcclusionAndLock.*passed' "$run/mac-release.log"
    grep -q 'testDualDecodedPixelsAndLateKeyAfterResize.*passed' "$run/mac-release.log"
    grep -q 'testPreserveOnlyOpenSlotsAndRequireNewVideo.*passed' "$run/mac-release.log"
    grep -q 'testNamedLayoutRestoresTwoIndependentPolicies.*passed' "$run/mac-release.log"
    grep -q 'Private boards: text both ways, images both ways' "$run/mac-release.log"
    grep -Eq 'Offline audio formats=[2-9][0-9]* packets=[1-9][0-9]* frames=[1-9][0-9]* errors=0' "$run/mac-release.log"
    grep -q 'Media probe automatic repair to decoded key' "$run/mac-release.log"
    if grep -Eq 'Test Case .* skipped|[1-9][0-9]* skipped' "$run/mac-release.log"; then exit 1; fi
    echo 'packaged-host PASS' | tee -a "$run/results"
    unset SILL_VIEWER_TEST_HOST
fi
if [[ ${1:-local} == hardware ]]; then
    echo "[3/3] Packaged Host, hardware 5K and all four color profiles"
    exec bash Scripts/MilestoneRetina/hardware.sh "$run/release/Studio/SillHost"
fi
if [[ ${1:-local} == retina ]]; then
    echo '[3/3] Isolated full-size software Retina and watchdog'
    bash Scripts/MilestoneRetina/check.sh stress
else
    echo '[3/3] Retina skipped. Use the retina option to include it.'
fi
