#!/bin/sh
# Builds /Applications/FX MIC.app. Signed with a real identity so the Accessibility grant survives rebuilds.
set -e
cd "$(dirname "$0")"
FW=~/.local/share/fxmic/usbmic
sum() { shasum -a 256 "$1" | cut -d' ' -f1; }
cat > Hashes.swift <<H
// written by build.sh
let uf2SHA = ["install": "$(sum $FW/ep2350-1.0.9-usbmic.uf2)", "restore": "$(sum $FW/ep2350-1.0.9-ORIGINAL-restore.uf2)"]
let fwSHA = ["usbmic": "$(sum $FW/ep2350-1.0.9-usbmic.bin)", "original": "$(head -c 790528 ~/.local/share/fxmic/firmware-backup/ep2350-1.0.9-flash-2MB.bin | shasum -a 256 | cut -d' ' -f1)"]
H
APP="${APP:-/Applications/FX MIC.app}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -O main.swift Icon.swift Hashes.swift -o "$APP/Contents/MacOS/FX MIC"
cp ui.html "$APP/Contents/Resources/"
# the app icon: the menu bar mic on a plate, drawn by appicon.swift
xcrun swiftc -O Icon.swift appicon.swift -o mkicon 2>/dev/null && ./mkicon AppIcon.iconset && iconutil -c icns AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns" && rm -rf mkicon AppIcon.iconset
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.fxmic.app</string>
<key>CFBundleName</key><string>FX MIC</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>FX MIC</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>FX MIC plays the Mic FX's sound through your Mac's speakers, and the sound lab's preview listens to your Mac's microphone.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
P
ID=$(security find-identity -v -p codesigning | awk '/^ *[0-9]+\)/{print $2; exit}')   # no identity = ad-hoc signature
codesign --force --sign "${ID:--}" "$APP" 2>&1 | tail -1
xcrun swiftc -O fxnote.swift -o fxnote 2>/dev/null || true
echo "built $APP"
