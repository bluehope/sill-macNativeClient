#!/bin/bash
# Offline only. No display, device, network, capture permissions or hardware encoder.
set -euo pipefail
cd "$(dirname "$0")/../.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
extra=()
for arg in "$@"; do
    if [[ "$arg" == --encode ]]; then
        # Same software-only CameraEncoder as Scripts/frame-check.
        grep -v '^import StreamProtocol$' iOSClient/CameraEncoder.swift > "$out/CameraEncoder.swift"
        extra=(-D WITH_ENCODER Sources/StreamProtocol/StreamMessage.swift "$out/CameraEncoder.swift")
        break
    fi
done
swiftc -O ${extra[@]+"${extra[@]}"} Scripts/desktop-workloads/{Scene,main}.swift -o "$out/workloads"
"$out/workloads" "$@"
