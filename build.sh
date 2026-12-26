#!/bin/bash
# Builds "Copy Speed.app" into build/.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Copy Speed.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/icon.iconset
( xcrun swiftc icon.swift -o build/icon && build/icon build/icon.iconset && iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/icon.icns" ) &
ICON=$!
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx14.0" main.swift -o "$APP/Contents/MacOS/CopySpeed"
wait $ICON
cat > "$APP/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Copy Speed</string>
<key>CFBundleExecutable</key><string>CopySpeed</string>
<key>CFBundleIdentifier</key><string>io.github.gnclvz1.copy-speed</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSRemovableVolumesUsageDescription</key><string>To show the speed of copies to USB drives and external disks.</string>
</dict></plist>
PL
rm -rf build/icon build/icon.iconset
codesign --force --sign - "$APP"
echo "Built $PWD/$APP"
