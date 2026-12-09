#!/usr/bin/env bash
# Build everything a release offers into build/release/:
#   unafk-host-<version>.dmg            the Mac host's installer
#   unafk-host-macos-<version>.zip      the Mac host, for hosts updating themselves
#   unafk-mac-<version>.zip             the Mac client
#   unafk-host-linux-<arch>.tar.gz      the Linux host (amd64, arm64)
#   unafk-android-<version>.apk         the phone app
#   unafk-quest-<version>.apk           the Meta Quest headset app
#   host-update.json, host-update.json.sig   what running hosts update from
#   SHA256SUMS
#
#   UNAFK_KEYSTORE=… UNAFK_KEYSTORE_PASSWORD=… UNAFK_UPDATE_KEY=… scripts/release.sh 0.2.0
#
# The APKs are signed with that keystore (see build.gradle.kts). Android only
# installs an update over a copy signed with the same key, so every release
# has to use the same one. The same goes for UNAFK_UPDATE_KEY, which signs the
# list hosts update from (host/updatelist), and for the identity the Mac host
# is signed with (scripts/build-host.sh): a Mac host only updates itself to a
# build signed like it is.
#
# .github/workflows/release.yml runs this with the keys from the repository's
# secrets. UNAFK_MAC_DIR=<folder> takes the Mac host's .dmg and .zip and the
# Mac client's .zip from there instead of building them.
# Nothing is uploaded: publishing is a separate step.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/release.sh <version>}"
: "${UNAFK_KEYSTORE:?set UNAFK_KEYSTORE to the release keystore}"
: "${UNAFK_KEYSTORE_PASSWORD:?set UNAFK_KEYSTORE_PASSWORD}"
[ -f "$UNAFK_KEYSTORE" ] || { echo "no keystore at $UNAFK_KEYSTORE" >&2; exit 1; }
: "${UNAFK_UPDATE_KEY:?set UNAFK_UPDATE_KEY to the key that signs the update list}"
[ -f "$UNAFK_UPDATE_KEY" ] || { echo "no update key at $UNAFK_UPDATE_KEY" >&2; exit 1; }
HOST_VERSION=$(sed -n 's/^const version = "\(.*\)"$/\1/p' host/state.go)
[ "$HOST_VERSION" = "$VERSION" ] || { echo "host/state.go says $HOST_VERSION, not $VERSION" >&2; exit 1; }
. ./env.sh

OUT=build/release
rm -rf "$OUT"
mkdir -p "$OUT"

scripts/build-bridge.sh
./gradlew --quiet :android:assembleRelease :app:assembleRelease
cp android/build/outputs/apk/release/android-release.apk "$OUT/unafk-android-$VERSION.apk"
cp app/build/outputs/apk/release/app-release.apk "$OUT/unafk-quest-$VERSION.apk"
# A release must not go out unsigned or signed with a debug key.
APKSIGNER=$(ls "$ANDROID_HOME"/build-tools/*/apksigner | sort -V | tail -1)
for apk in "$OUT"/*.apk; do
    "$APKSIGNER" verify --print-certs "$apk" | grep -q "CN=Android Debug" \
        && { echo "$apk is signed with a debug key" >&2; exit 1; }
    "$APKSIGNER" verify "$apk"
done

if [ -n "${UNAFK_MAC_DIR:-}" ]; then
    cp "$UNAFK_MAC_DIR/unafk-host-$VERSION.dmg" "$UNAFK_MAC_DIR/unafk-host-macos-$VERSION.zip" \
        "$UNAFK_MAC_DIR/unafk-mac-$VERSION.zip" "$OUT/"
else
    scripts/build-host.sh
    scripts/package-host-mac.sh "$OUT"
    scripts/build-mac-client.sh
    if [ -n "${UNAFK_SIGN_IDENTITY:-}" ]; then
        scripts/sign-mac-client.sh build/unafk.app --out "$OUT"
    else
        ditto -c -k --keepParent build/unafk.app "$OUT/unafk-mac-$VERSION.zip"
    fi
fi
scripts/build-host-linux.sh "$OUT"
(cd host && go run ./updatelist -version "$VERSION" -dir "../$OUT" -key "$UNAFK_UPDATE_KEY")

(cd "$OUT" && shasum -a 256 unafk-* host-update.json > SHA256SUMS && cat SHA256SUMS)
echo "release $VERSION is in $OUT"
