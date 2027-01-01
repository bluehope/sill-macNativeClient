#!/bin/bash
set -euo pipefail
dst=${1:?new staging directory}
mkdir -p "$dst"
lib=$PWD/.build/release
mod=$(basename "$PWD" | tr '-' '_')
swift build --product SillViewer -c release -j 3
swiftc -O -target arm64-apple-macos14.4 -package-name "$mod" -I "$lib" Scripts/Milestones/dual/Probe.swift \
    "$lib/MacViewerKit.o" "$lib/StreamProtocol.o" "$lib/SillAudio.o" -o "$dst/Probe"
swift build --product SillHost -c release -j 3
mkdir "$dst/stage"
cp "$lib/SillHost" Scripts/Milestones/dual/Trial.command "$dst/stage/"
chmod 700 "$dst/stage/Trial.command" "$dst/stage/SillHost"
