#!/usr/bin/env bash
# Turn build/unafk-host.app (scripts/build-host.sh) into what a release offers:
#   <out>/unafk-host-<version>.dmg         the installer people download
#   <out>/unafk-host-macos-<version>.zip   the same app, for hosts updating themselves
#
#   scripts/package-host-mac.sh [out-dir]          (default build/release)
#
# With a notary login the app and the installer are also notarised by Apple,
# so they open without a warning. That needs a build signed with a Developer
# ID (UNAFK_SIGN_IDENTITY, see build-host.sh) and a login saved once with
#   xcrun notarytool store-credentials unafk-notary --apple-id <email> --team-id <TEAMID>
# (another profile: UNAFK_NOTARY_PROFILE; another keychain: UNAFK_NOTARY_KEYCHAIN).
# It uploads the app to Apple. Without the login nothing is uploaded.
#
# The installer window is laid out by dmgbuild (pip install dmgbuild; uvx and
# pipx are also tried), which writes it without needing Finder.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${1:-build/release}
APP=build/unafk-host.app
[ -d "$APP" ] || { echo "no $APP; run scripts/build-host.sh first" >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
ZIP="$OUT/unafk-host-macos-$VERSION.zip"
DMG="$OUT/unafk-host-$VERSION.dmg"
PROFILE=${UNAFK_NOTARY_PROFILE:-unafk-notary}
KEYCHAIN=${UNAFK_NOTARY_KEYCHAIN:+--keychain "$UNAFK_NOTARY_KEYCHAIN"}
mkdir -p "$OUT"
rm -f "$ZIP" "$DMG"

NOTARIZE=0
# shellcheck disable=SC2086
if [ -n "${UNAFK_SIGN_IDENTITY:-}" ] && xcrun notarytool history --keychain-profile "$PROFILE" $KEYCHAIN >/dev/null 2>&1; then
    NOTARIZE=1
fi
notarize() {
    # shellcheck disable=SC2086
    xcrun notarytool submit "$1" --keychain-profile "$PROFILE" $KEYCHAIN --wait
}

ditto -c -k --keepParent "$APP" "$ZIP"
if [ "$NOTARIZE" = 1 ]; then
    notarize "$ZIP"
    xcrun stapler staple "$APP"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
fi

if command -v dmgbuild >/dev/null; then DMGBUILD=(dmgbuild)
elif command -v uvx >/dev/null; then DMGBUILD=(uvx dmgbuild)
elif command -v pipx >/dev/null; then DMGBUILD=(pipx run dmgbuild)
else echo "dmgbuild not found: pip install dmgbuild" >&2; exit 1
fi
"${DMGBUILD[@]}" -s host/installer/dmg-settings.py -D app="$APP" "unafk host $VERSION" "$DMG"

if [ -n "${UNAFK_SIGN_IDENTITY:-}" ]; then
    SIGN_KEYCHAIN=${UNAFK_SIGN_KEYCHAIN:+--keychain "$UNAFK_SIGN_KEYCHAIN"}
    # shellcheck disable=SC2086
    codesign --force --timestamp $SIGN_KEYCHAIN -s "$UNAFK_SIGN_IDENTITY" "$DMG"
fi
if [ "$NOTARIZE" = 1 ]; then
    notarize "$DMG"
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
    spctl -a -vv -t open --context context:primary-signature "$DMG"
    spctl -a -vv -t exec "$APP"
    echo "signed and notarised: $DMG"
else
    echo "NOT notarised (no Developer ID build, or no notary login $PROFILE): $DMG"
fi
