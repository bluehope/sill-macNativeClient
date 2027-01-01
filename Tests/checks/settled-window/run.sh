#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/SettledWindowSize.swift Sources/SillHost/ResizeBurst.swift "$here/main.swift" -o "$out/check"
"$out/check"
