#!/usr/bin/env bash
# Sign the Mac client with a Developer ID, have Apple notarise it, and zip it,
# so any Mac opens it without a warning.
#
#   UNAFK_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
#     scripts/sign-mac-client.sh [build/unafk.app] [--no-notarize] [--out DIR]
#
# The result is DIR/unafk-mac-<version>.zip (DIR defaults to the app's folder),
# which is what a release offers.
#
# The identity must be in a keychain on this Mac. Notarising needs a login
# saved once with
#   xcrun notarytool store-credentials unafk-notary --apple-id <email> --team-id <TEAMID>
# (another profile name: UNAFK_NOTARY_PROFILE; other keychains:
# UNAFK_SIGN_KEYCHAIN, UNAFK_NOTARY_KEYCHAIN). It uploads the app to Apple.
# Without the profile, or with --no-notarize, the app is signed only.
#
# The client is one binary with no helpers, and needs no entitlements under
# the hardened runtime: it only makes outgoing connections and plays sound.
set -euo pipefail
APP=build/unafk.app
NOTARIZE=1
OUT=
while [ $# -gt 0 ]; do
    case "$1" in
        --no-notarize) NOTARIZE=0 ;;
        --out) OUT=$2; shift ;;
        *) APP=$1 ;;
    esac
    shift
done
: "${UNAFK_SIGN_IDENTITY:?set UNAFK_SIGN_IDENTITY to your Developer ID Application identity}"
PROFILE=${UNAFK_NOTARY_PROFILE:-unafk-notary}
[ -d "$APP" ] || { echo "no app at $APP; run scripts/build-mac-client.sh first" >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
OUT=${OUT:-$(dirname "$APP")}
mkdir -p "$OUT"
ZIP="$OUT/unafk-mac-$VERSION.zip"
SIGN_KEYCHAIN=${UNAFK_SIGN_KEYCHAIN:+--keychain "$UNAFK_SIGN_KEYCHAIN"}
NOTARY_KEYCHAIN=${UNAFK_NOTARY_KEYCHAIN:+--keychain "$UNAFK_NOTARY_KEYCHAIN"}

xattr -cr "$APP"
# shellcheck disable=SC2086
codesign --force --options runtime --timestamp $SIGN_KEYCHAIN -s "$UNAFK_SIGN_IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

# shellcheck disable=SC2086
if [ "$NOTARIZE" = 1 ] && ! xcrun notarytool history --keychain-profile "$PROFILE" $NOTARY_KEYCHAIN >/dev/null 2>&1; then
    echo "no notary login named $PROFILE: signing only" >&2
    NOTARIZE=0
fi
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
if [ "$NOTARIZE" = 1 ]; then
    # shellcheck disable=SC2086
    xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" $NOTARY_KEYCHAIN --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    xcrun stapler validate "$APP"
    spctl -a -vv -t exec "$APP"
    echo "signed and notarised: $ZIP"
else
    echo "signed, NOT notarised: $ZIP"
fi
