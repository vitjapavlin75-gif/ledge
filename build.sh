#!/bin/sh
# Builds Ledge.app (Apple Silicon + Intel) into ./build. Run it with: open build/Ledge.app
set -e
cd "$(dirname "$0")"
APP=build/Ledge.app
TMP=$(mktemp -d)
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
for ARCH in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$ARCH-apple-macos14.0" -o "$TMP/Ledge-$ARCH" Sources/*.swift
done
lipo -create "$TMP/Ledge-arm64" "$TMP/Ledge-x86_64" -output "$APP/Contents/MacOS/Ledge"
rm -rf "$TMP"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Ledge</string>
  <key>CFBundleDisplayName</key><string>Ledge</string>
  <key>CFBundleIdentifier</key><string>local.ledge.notch</string>
  <key>CFBundleExecutable</key><string>Ledge</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Ledge shows your Apple Calendar events next to your tasks in the notch, and can add tasks with a time to your calendar.</string>
  <key>NSCalendarsUsageDescription</key><string>Ledge shows your Apple Calendar events next to your tasks in the notch, and can add tasks with a time to your calendar.</string>
  <key>NSAppleEventsUsageDescription</key><string>Ledge shows what's playing in Music, Spotify and SoundCloud, and lets you pause and skip songs from the notch.</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/Ledge"))"
# A zip you can share or attach to a GitHub release.
ditto -c -k --keepParent "$APP" build/Ledge.zip
echo "Packaged build/Ledge.zip ($(du -h build/Ledge.zip | cut -f1))"
