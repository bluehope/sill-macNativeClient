#!/bin/bash
# A standalone macOS viewer using this checkout's StreamProtocol and SillHost.
# Nothing is installed, started or paired by this script.
set -euo pipefail
cd "$(dirname "$0")/.."
port=$(bash Scripts/Milestones/Studio.command --print-port)
[[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]] || exit 2
out="${1:-$PWD/.build/native-viewer}"
if [[ -e "$out" ]]; then echo "Choose a new output directory: $out" >&2; exit 1; fi
swift build -c release --product SillViewer -Xswiftc -num-threads -Xswiftc 2 -j "${SILL_BUILD_JOBS:-3}"
swift build -c release --product SillDockProxy -Xswiftc -num-threads -Xswiftc 2 -j "${SILL_BUILD_JOBS:-3}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
app="$out/Sill Native 7547.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp .build/release/SillViewer "$contents/MacOS/"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Packaging/Info.plist)"
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>io.github.bluehope.sill-native-7547.viewer</string>
    <key>CFBundleExecutable</key><string>SillViewer</string>
    <key>CFBundleDisplayName</key><string>Sill Native 7547</string>
    <key>CFBundleName</key><string>Sill Native 7547</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>7547.1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>SillNativePort</key><string>$port</string>
    <key>NSBonjourServices</key><array><string>_sill._tcp</string></array>
    <key>NSLocalNetworkUsageDescription</key><string>Connect to the Sill host you select on your network.</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
</dict></plist>
PLIST
plutil -lint "$contents/Info.plist"
xcrun actool --compile "$contents/Resources" --platform macosx --minimum-deployment-target 14.0 \
    --app-icon AppIcon --output-partial-info-plist "$out/icon.plist" "$PWD/Packaging/AppIcon.icon"
mv "$out/icon.plist" .build/native-viewer-icon.plist
helper="$app/Contents/Helpers/SillDockProxy.app"
mkdir -p "$helper/Contents/MacOS"
cp ".build/release/SillDockProxy" "$helper/Contents/MacOS/SillDockProxy"
cat > "$helper/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>SillDockProxy</string>
	<key>CFBundleIdentifier</key><string>io.github.bluehope.sill-native-7547.viewer.dock</string>
	<key>CFBundleName</key><string>Sill Dock Icon</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleVersion</key><string>7547.1</string>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$helper"
cp LICENSE "$contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
ditto -c -k --keepParent "$app" "$out/Viewer.zip"
echo "$app"
