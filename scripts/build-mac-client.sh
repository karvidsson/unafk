#!/usr/bin/env bash
# Build the Mac client and testbench into build/unafk.app.
# The same binary is the command line bench:
#   build/unafk.app/Contents/MacOS/unafk-mac bench <host> --seconds 10
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/unafk.app
swift build -c release --package-path apple
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp apple/.build/release/unafk-mac "$APP/Contents/MacOS/unafk-mac"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>app.unafk.mac</string>
    <key>CFBundleName</key><string>unafk</string>
    <key>CFBundleDisplayName</key><string>unafk</string>
    <key>CFBundleExecutable</key><string>unafk-mac</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSLocalNetworkUsageDescription</key><string>unafk connects to your own computers to show their screens.</string>
</dict>
</plist>
PLIST
VERSION=$(sed -n 's/^let appVersion = "\(.*\)"$/\1/p' apple/Sources/unafk-mac/main.swift)
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
codesign --force -s - "$APP"
echo "built $APP"
