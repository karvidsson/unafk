#!/usr/bin/env bash
# Build the Mac host into build/unafk-host.app, for Apple silicon and Intel.
#
# How it is signed, first match:
#   UNAFK_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)"
#       a Developer ID in a keychain on this Mac, with the hardened runtime, as
#       Apple's notary service wants (scripts/package-host-mac.sh does the rest)
#   signing/questremote-signing.keychain-db
#       the local identity from scripts/make-signing-identity.sh
#   otherwise ad hoc: macOS asks for the approvals again after every rebuild,
#       and such a build never updates itself
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/unafk-host.app
VERSION=$(sed -n 's/^const version = "\(.*\)"$/\1/p' host/state.go)
[ -n "$VERSION" ] || { echo "no version in host/state.go" >&2; exit 1; }
# Released builds, signed with the Developer ID, are dev.unafk.host. Builds
# signed with the local identity keep the id they always had, so the approvals
# given to them on the Macs they were built on stay.
BUNDLE_ID=dev.questremote.host
[ -n "${UNAFK_SIGN_IDENTITY:-}" ] && BUNDLE_ID=dev.unafk.host
export MACOSX_DEPLOYMENT_TARGET=13.0
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/fonts" build/host-arch
for arch in arm64 amd64; do
    clang_arch=$arch; [ "$arch" = amd64 ] && clang_arch=x86_64
    (cd host && CGO_ENABLED=1 GOOS=darwin GOARCH=$arch CC="clang -arch $clang_arch" \
        go build -trimpath -ldflags "-s -w" -o "../build/host-arch/unafk-host-$arch" .)
done
lipo -create build/host-arch/unafk-host-arm64 build/host-arch/unafk-host-amd64 -output "$APP/Contents/MacOS/unafk-host"
# The interface's two typefaces (the same files the Android apps use).
cp shared/src/main/assets/fonts/*.ttf "$APP/Contents/Resources/fonts/"
cp host/installer/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
clang -O2 -fobjc-arc -arch arm64 -arch x86_64 -o "$APP/Contents/MacOS/unafk-capture" host/capture/unafk-capture.m \
    -framework Foundation -framework ScreenCaptureKit -framework VideoToolbox \
    -framework CoreMedia -framework CoreVideo -framework CoreGraphics
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>unafk host</string>
    <key>CFBundleDisplayName</key><string>unafk host</string>
    <key>CFBundleExecutable</key><string>unafk-host</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>unafk host shares this Mac's screen with your own devices.</string>
</dict>
</plist>
PLIST
# macOS remembers the Screen Recording and Accessibility approvals per
# signature, so a fixed identity keeps them across rebuilds and updates.
KC="$PWD/signing/questremote-signing.keychain-db"
if [ -n "${UNAFK_SIGN_IDENTITY:-}" ]; then
    KEYCHAIN=${UNAFK_SIGN_KEYCHAIN:+--keychain "$UNAFK_SIGN_KEYCHAIN"}
    # shellcheck disable=SC2086
    codesign --force --options runtime --timestamp $KEYCHAIN -s "$UNAFK_SIGN_IDENTITY" "$APP/Contents/MacOS/unafk-capture"
    # shellcheck disable=SC2086
    codesign --force --options runtime --timestamp $KEYCHAIN -s "$UNAFK_SIGN_IDENTITY" "$APP"
elif [ -f "$KC" ]; then
    security unlock-keychain -p questremote-local-signing "$KC"
    codesign --force --keychain "$KC" -s "Quest Remote Local Signing" "$APP/Contents/MacOS/unafk-capture"
    codesign --force --keychain "$KC" -s "Quest Remote Local Signing" "$APP"
else
    codesign --force -s - "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "built $APP ($VERSION)"
