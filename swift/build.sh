#!/bin/bash
# Builds Encore.app from the Swift sources. No Xcode required.

# Xcode is installed but its licence has not been accepted, which blocks
# builds. Use the Command Line Tools toolchain, which needs no licence step.
# This local certificate keeps macOS TCC's app identity stable across builds.
export DEVELOPER_DIR=/Library/Developer/CommandLineTools

set -e
cd "$(dirname "$0")"
APP="${1:-build/Encore.app}"
rm -rf build "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -parse-as-library -O \
    -target arm64-apple-macosx14.0 \
    Sources/*.swift \
    -o "$APP/Contents/MacOS/Encore"

# The icon is drawn by the app, so the Finder icon and the animated Dock
# frames can never fall out of step.
"$APP/Contents/MacOS/Encore" --export-icons /tmp/Encore.iconset
iconutil -c icns /tmp/Encore.iconset -o "$APP/Contents/Resources/Encore.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Encore</string>
    <key>CFBundleDisplayName</key><string>Encore</string>
    <key>CFBundleIdentifier</key><string>com.santiago.encore</string>
    <key>CFBundleVersion</key><string>2.0</string>
    <key>CFBundleShortVersionString</key><string>2.0</string>
    <key>CFBundleExecutable</key><string>Encore</string>
    <key>CFBundleIconFile</key><string>Encore</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --sign "Sweep Local Signing" --identifier com.santiago.encore "$APP"
echo "built $APP"
