#!/bin/bash
# Sill Host Preview (Sources/SillTrialHost): .build/Sill Host Preview.app, a menu bar Host to try this branch beside Sill.app.
# It has its own bundle ID, port and keychain items, and it is signed ad hoc unless
# SILL_SIGN_IDENTITY names an identity: then macOS asks for its privacy grants again after every build.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release -j "${SILL_JOBS:-3}" --product SillTrialHost
app=".build/Sill Host Preview.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/SillTrialHost "$app/Contents/MacOS/SillTrialHost"
cp LICENSE "$app/Contents/Resources/LICENSE"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDisplayName</key><string>Sill Host Preview</string>
	<key>CFBundleExecutable</key><string>SillTrialHost</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIconName</key><string>AppIcon</string>
	<key>CFBundleIdentifier</key><string>io.github.bluehope.sill-host-preview</string>
	<key>CFBundleName</key><string>Sill Host Preview</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>0.8.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>LSUIElement</key><true/>
	<key>NSAudioCaptureUsageDescription</key><string>페어링한 MacBook으로 이 Mac의 소리를 보냅니다.</string>
	<key>NSBonjourServices</key><array><string>_sill._tcp</string></array>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSLocalNetworkUsageDescription</key><string>페어링한 MacBook과 화면을 공유하고 주변 Mac에 이 Mac을 표시합니다.</string>
</dict>
</plist>
PLIST
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$app/Contents/Info.plist"
# The trial Viewer's icon (Scripts/make-client-app.sh), in green.
icon="$PWD/.build/trial-host-icon"
rm -rf "$icon"; mkdir -p "$icon"
cp -R Packaging/AppIcon.icon "$icon/AppIcon.icon"
sed -i '' -e 's/srgb:0.10196,0.10196,0.10980/srgb:0.16000,0.62000,0.50000/' -e 's/srgb:0.00000,0.00000,0.00000/srgb:0.03000,0.30000,0.26000/' "$icon/AppIcon.icon/icon.json"
xcrun actool --compile "$PWD/$app/Contents/Resources" --platform macosx --minimum-deployment-target 14.0 --app-icon AppIcon \
    --output-partial-info-plist "$icon/icon.plist" "$icon/AppIcon.icon" > "$icon/actool.log"
identity="${SILL_SIGN_IDENTITY:--}"   # the same identity each time keeps the privacy grants across builds
codesign --force --timestamp=none --sign "$identity" ${SILL_SIGN_KEYCHAIN:+--keychain "$SILL_SIGN_KEYCHAIN"} "$app"
codesign --verify --strict "$app"
echo "Built $app"
