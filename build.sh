#!/bin/zsh
# Builds "Headphone Catalyst.app" (menu bar app) next to this script.
set -e
cd "${0:A:h}"
APP="Headphone Catalyst.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
swiftc -parse-as-library -swift-version 5 -O -target arm64-apple-macos14.0 \
  Sources/*.swift -framework IOBluetooth -o "$APP/Contents/MacOS/HeadphoneCatalyst"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.headphonecatalyst</string>
  <key>CFBundleName</key><string>Headphone Catalyst</string>
  <key>CFBundleDisplayName</key><string>Headphone Catalyst</string>
  <key>CFBundleExecutable</key><string>HeadphoneCatalyst</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Headphone Catalyst talks to your headphones to change noise control, EQ and other settings.</string>
</dict></plist>
EOF
codesign -s - -f --deep "$APP" >/dev/null 2>&1
echo "Built $PWD/$APP"

# --install: copy into /Applications so it shows in Finder, Launchpad and Spotlight.
if [[ "$1" == "--install" ]]; then
  pkill -x HeadphoneCatalyst 2>/dev/null || true
  sleep 1
  rm -rf "/Applications/$APP"
  cp -R "$APP" /Applications/
  echo "Installed /Applications/$APP"
fi
