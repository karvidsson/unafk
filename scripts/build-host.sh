#!/usr/bin/env bash
# Build the Mac host into build/unafk-host.app.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/unafk-host.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
(cd host && go build -o "../$APP/Contents/MacOS/unafk-host" .)
# The interface's two typefaces (the same files the Android apps use).
mkdir -p "$APP/Contents/Resources/fonts"
cp shared/src/main/assets/fonts/*.ttf "$APP/Contents/Resources/fonts/"
clang -O2 -fobjc-arc -o "$APP/Contents/MacOS/unafk-capture" host/capture/unafk-capture.m \
    -framework Foundation -framework ScreenCaptureKit -framework VideoToolbox \
    -framework CoreMedia -framework CoreVideo -framework CoreGraphics
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>dev.questremote.host</string>
    <key>CFBundleName</key><string>unafk host</string>
    <key>CFBundleDisplayName</key><string>unafk host</string>
    <key>CFBundleExecutable</key><string>unafk-host</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>4</string>
    <key>LSUIElement</key><true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>unafk host shares this Mac's screen with your own devices.</string>
</dict>
</plist>
PLIST
# With a local signing identity (scripts/make-signing-identity.sh) macOS keeps
# the Screen Recording and Accessibility approvals across rebuilds. Without
# one the build is ad-hoc signed and must be re-approved after every rebuild.
KC="$PWD/signing/questremote-signing.keychain-db"
if [ -f "$KC" ]; then
    security unlock-keychain -p questremote-local-signing "$KC"
    codesign --force --keychain "$KC" -s "Quest Remote Local Signing" "$APP/Contents/MacOS/unafk-capture"
    codesign --force --keychain "$KC" -s "Quest Remote Local Signing" "$APP"
else
    codesign --force -s - "$APP"
fi
echo "built $APP"
