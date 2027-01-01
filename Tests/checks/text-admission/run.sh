#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
swiftc Sources/SillHost/{TextAdmission,TextPacer,AgeBudget}.swift Tests/checks/text-admission/main.swift -o "$out/check"
"$out/check"
