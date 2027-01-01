#!/bin/bash
# Isolated checks only. No installed apps, host sessions or display modes are changed.
set -euo pipefail
cd "$(dirname "$0")/../.."
jobs=${SILL_BUILD_JOBS:-3}
mkdir -p .build
run=$(mktemp -d "$PWD/.build/milestones-XXXXXXXX")
echo "Evidence $run"
git rev-parse HEAD >"$run/base"
git status --short >"$run/status"
sw_vers >"$run/platform"
swift --version >>"$run/platform"
find Sources Tests/MacViewerTests Tests/checks Scripts/Milestones Scripts/MilestoneRetina Scripts/run-mac-milestones.sh Scripts/MacVideoLab Scripts/make-native-viewer.sh Package.swift -type f -not -name '.DS_Store' -not -path '*/__pycache__/*' -print0 | xargs -0 shasum -a 256 >"$run/inputs"
stage() {
    local name=$1
    shift
    echo "[$name] $*"
    if "$@" >"$run/$name.log" 2>&1; then
        echo "$name PASS" >> "$run/results"
    else
        echo "$name FAIL" >> "$run/results"
        tail -25 "$run/$name.log"
        exit 1
    fi
}
stage host swift build -j "$jobs" --product SillHost
export SILL_VIEWER_TEST_HOST="$PWD/.build/debug/SillHost"
test -x "$SILL_VIEWER_TEST_HOST"
stage mac swift test -j "$jobs" --filter MacViewerTests
# A filtered XCTest command can return success with no matching tests.
grep -Eq 'Executed [1-9][0-9]* tests?, with 0 failures' "$run/mac.log"
grep -q 'testDualDecodedPixelsAndLateKeyAfterResize.*passed' "$run/mac.log"
grep -q 'testPreserveOnlyOpenSlotsAndRequireNewVideo.*passed' "$run/mac.log"
grep -q 'testNamedLayoutRestoresTwoIndependentPolicies.*passed' "$run/mac.log"
grep -q 'Private boards: text both ways, images both ways' "$run/mac.log"
grep -Eq 'Offline audio formats=[2-9][0-9]* packets=[1-9][0-9]* frames=[1-9][0-9]* errors=0' "$run/mac.log"
grep -q 'Media probe automatic repair to decoded key' "$run/mac.log"
if grep -Eq 'Test Case .* skipped|[1-9][0-9]* skipped' "$run/mac.log"; then
    echo "Skipped required test" >&2
    exit 1
fi
stage budget-compile swiftc Sources/SillHost/AgeBudget.swift Scripts/MacVideoLab/CheckBudget.swift -o "$run/age-budget"
stage budget "$run/age-budget"
stage trial-guard python3 -B Scripts/Milestones/dual/test_live.py
stage trial-shell bash -n Scripts/Milestones/dual/Trial.command
stage timing python3 -B Scripts/MacVideoLab/test_framebench.py
stage policy Tests/checks/run-all.sh text-admission login-key-gate lock-policy wire-registry wire-floor repo-rules remote-drain settled-window keyframe-recovery capture-scale capture-restart audio-codec audio-playout clipboard gestures menus virtual-desktop
if [[ ${1:-} == --release ]]; then
    stage host-release swift build -c release -j "$jobs" --product SillHost
    stage admission-compile swiftc -I .build/release .build/release/StreamProtocol.o \
        Sources/SillHost/{AgeBudget,TextPacer,TextAdmission,FramePacer}.swift \
        Scripts/Milestones/CheckAdmission.swift -o "$run/admission"
    stage admission-default env SILL_TEXT_ADMISSION=0 "$run/admission"
    stage admission-hold env SILL_TEXT_ADMISSION=hold "$run/admission"
    stage admission-cadence env SILL_TEXT_ADMISSION=cadence "$run/admission"
    stage admission-text env SILL_TEXT_ADMISSION=1 "$run/admission"
    stage viewer-release bash Scripts/make-native-viewer.sh "$run/release"
    stage dock-compile swiftc -I .build/release Sources/SillViewer/DockProxies.swift Scripts/Milestones/CheckDock.swift -o "$run/check-dock"
    stage dock "$run/check-dock" "$run/release/Sill Native 7482.app"
    mkdir "$run/release/Studio"
    cp .build/release/SillHost Scripts/Milestones/Studio.command LICENSE "$run/release/Studio/"
    stage host-help "$run/release/Studio/SillHost" --help
    stage host-script bash -n "$run/release/Studio/Studio.command"
    ditto -c -k --keepParent "$run/release/Studio" "$run/release/Studio.zip"
    for file in Viewer Studio; do unzip -tq "$run/release/$file.zip"; done
    shasum -a 256 "$run/release/Studio/SillHost" "$run/release/Viewer.zip" "$run/release/Studio.zip" >"$run/binaries"
fi
shasum -a 256 --check --quiet "$run/inputs"
echo "integrity PASS" >>"$run/results"
cat "$run/results"
