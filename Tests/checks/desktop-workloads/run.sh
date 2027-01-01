#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Scripts/desktop-workloads/Scene.swift "$here/main.swift" -o "$out/check"
"$out/check"
