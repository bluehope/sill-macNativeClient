#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
opts=(-target "$(uname -m)-apple-macos14.4" -package-name Sill)
swiftc "${opts[@]}" -whole-module-optimization -emit-module -emit-object -module-name StreamProtocol \
  Sources/StreamProtocol/*.swift -o "$out/StreamProtocol.o" -emit-module-path "$out/StreamProtocol.swiftmodule"
swiftc "${opts[@]}" -I "$out" Sources/SillHost/{TextAdmission,TextPacer,DesktopStreamPlan}.swift \
  "$out/StreamProtocol.o" Tests/checks/desktop-stream-plan/main.swift -o "$out/check"
"$out/check"
