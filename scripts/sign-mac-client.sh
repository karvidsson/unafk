#!/usr/bin/env bash
# Sign the Mac client with a Developer ID, have Apple notarise it, and zip it,
# so any Mac opens it without a warning.
#
#   UNAFK_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
#     scripts/sign-mac-client.sh [build/unafk.app] [--no-notarize]
#
# The identity must be in a keychain on this Mac. Notarising needs a login
# saved once with
#   xcrun notarytool store-credentials unafk-notary --apple-id <email> --team-id <TEAMID>
# (another profile name: UNAFK_NOTARY_PROFILE). It uploads the app to Apple.
# Without the profile, or with --no-notarize, the app is signed only.
#
# The client is one binary with no helpers, and needs no entitlements under
# the hardened runtime: it only makes outgoing connections and plays sound.
set -euo pipefail
APP=build/unafk.app
NOTARIZE=1
for a in "$@"; do
    case "$a" in
        --no-notarize) NOTARIZE=0 ;;
        *) APP=$a ;;
    esac
done
: "${UNAFK_SIGN_IDENTITY:?set UNAFK_SIGN_IDENTITY to your Developer ID Application identity}"
PROFILE=${UNAFK_NOTARY_PROFILE:-unafk-notary}
[ -d "$APP" ] || { echo "no app at $APP; run scripts/build-mac-client.sh first" >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
ZIP="$(dirname "$APP")/unafk-mac-$VERSION.zip"

xattr -cr "$APP"
codesign --force --options runtime --timestamp -s "$UNAFK_SIGN_IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

if [ "$NOTARIZE" = 1 ] && ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    echo "no notary login named $PROFILE: signing only" >&2
    NOTARIZE=0
fi
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
if [ "$NOTARIZE" = 1 ]; then
    xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    xcrun stapler validate "$APP"
    spctl -a -vv -t exec "$APP"
    echo "signed and notarised: $ZIP"
else
    echo "signed, NOT notarised: $ZIP"
fi
