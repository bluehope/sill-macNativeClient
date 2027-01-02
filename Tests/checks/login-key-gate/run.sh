#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -parse-as-library Sources/SillHost/LoginKeyGate.swift "$here/main.swift" -o "$out/check"
"$out/check"
