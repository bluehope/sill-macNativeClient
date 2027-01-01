#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=${1:?Pass a new output folder}
icon=${2:?Pass the Sill app icon file}
[[ -f $icon && ! -e $out ]]
umask 077
nice -n 15 swift build -c release -j 2 --product SillStudio -Xswiftc -num-threads -Xswiftc 2
app="$out/Sill Studio Menu 7547.app"
mkdir -p "$app/Contents"/{MacOS,Resources}
cp .build/release/SillStudio "$app/Contents/MacOS/SillStudio"
cp LICENSE "$app/Contents/Resources/LICENSE"
cp "$icon" "$app/Contents/Resources/AppIcon.icns"
cat >"$app/Contents/Info.plist" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIdentifier</key><string>io.github.bluehope.sill-native-7547.studio-menu</string>
<key>CFBundleExecutable</key><string>SillStudio</string>
<key>CFBundleName</key><string>Sill Studio Menu 7547</string>
<key>CFBundleDisplayName</key><string>Sill Studio Menu 7547</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleShortVersionString</key><string>0.8.0</string>
<key>CFBundleVersion</key><string>7547.1</string>
<key>LSMinimumSystemVersion</key><string>14.4</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSBonjourServices</key><array><string>_sill._tcp</string></array>
<key>NSLocalNetworkUsageDescription</key><string>페어링한 MacBook과 화면을 공유하고 주변 Mac에 Studio를 표시합니다.</string>
<key>NSScreenCaptureUsageDescription</key><string>선택한 화면과 앱 창을 페어링한 Viewer로 전송합니다.</string>
</dict></plist>
XML
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --norsrc --keepParent "$app" "$out/Sill-Studio-Menu-7547.zip"
(cd "$out"; shasum -a 256 Sill-Studio-Menu-7547.zip "Sill Studio Menu 7547.app/Contents/MacOS/SillStudio" > SHA256)
