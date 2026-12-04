#!/bin/zsh
# Builds the cmfctl test tool as a tiny app bundle (macOS only grants Bluetooth to apps).
set -e
cd "${0:A:h}"
APP=CMFControl.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
swiftc -swift-version 5 -O -target arm64-apple-macos14.0 main.swift -framework IOBluetooth -o "$APP/Contents/MacOS/cmfctl"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.cmfcontrol</string>
  <key>CFBundleName</key><string>CMFControl</string>
  <key>CFBundleExecutable</key><string>cmfctl</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key><string>cmfctl talks to your headphones to change their settings.</string>
</dict></plist>
PLIST
codesign -s - -f --deep "$APP" >/dev/null 2>&1
echo "Built $PWD/$APP — use ./run.sh <command>"
