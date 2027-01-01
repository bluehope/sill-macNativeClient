#!/bin/bash
# Run from repo root. Pass the exact 7473 worktree and output folder.
set -eu
a=$1
b=$2
mkdir -p "$b/bin" "$b/logs" "$b/probe" "$b/evidence"
t=$PWD/Scripts/FitFinal
mod=sill_mac_fit_windows; lib="$a/.build/release"
 swiftc -O -target arm64-apple-macos14.4 -package-name $mod -I "$lib" "$t/Observer.swift" "$lib/MacViewerKit.o" "$lib/StreamProtocol.o" -o "$b/bin/Viewer" > "$b/logs/buildA" 2>&1 || { head -17 "$b/logs/buildA";exit 1; }
set -e; swiftc -O "$t/main.swift" "$t/Browser.swift" Sources/SillHost/VirtualDisplay.swift -o "$b/bin/Stage" >"$b/logs/compile-stage" 2>&1 || { grep -A2 'error:' "$b/logs/compile-stage"|head -15; exit 1; }; set -e; app="$b/bin/Stage.app"; mkdir -p "$app/Contents/MacOS"
cp "$b/bin/Stage" "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.sill.live7478</string>
<key>CFBundleName</key><string>Sill Studio Test 7478</string>
<key>CFBundleExecutable</key><string>Stage</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSUIElement</key><true/>
<key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PL
codesign --force --sign - "$app"
app="$b/bin/Size.app"; mkdir -p "$app/Contents/MacOS"; sed -e 's/Stage/Size/g;s/live7478/size7478/g;s/Studio Test/Resize Test/' "$b/bin/Stage.app/Contents/Info.plist" > "$app/Contents/Info.plist"
swiftc -O "$t/Size.swift" -o "$app/Contents/MacOS/Size" >"$b/logs/buildSize" 2>&1 || { head "$b/logs/buildSize"; exit 1; }
codesign --force --sign - "$app"
swiftc -O "$t/make-video.swift" -o "$b/bin/mov"
"$b/bin/mov" "$b/bin/pattern.mov"
