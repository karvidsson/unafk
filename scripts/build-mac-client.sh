#!/usr/bin/env bash
# Build the Mac client and testbench into build/unafk.app.
# The same binary is the command line bench:
#   build/unafk.app/Contents/MacOS/unafk-mac bench <host> --seconds 10
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/unafk.app
# One binary for Apple silicon and Intel. The version is the release's, the
# same as the host's.
VERSION=$(sed -n 's/^const version = "\(.*\)"$/\1/p' host/state.go)
for arch in arm64 x86_64; do
    swift build -c release --package-path apple --triple "$arch-apple-macosx13.0"
done
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create apple/.build/arm64-apple-macosx/release/unafk-mac apple/.build/x86_64-apple-macosx/release/unafk-mac \
    -output "$APP/Contents/MacOS/unafk-mac"
cp host/installer/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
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
    <key>CFBundleShortVersionString</key><string>0</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSLocalNetworkUsageDescription</key><string>unafk connects to your own computers to show their screens.</string>
</dict>
</plist>
PLIST
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
codesign --force -s - "$APP"
echo "built $APP"
