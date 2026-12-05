#!/usr/bin/env bash
# Build everything a release offers into build/release/:
#   unafk-host-macos-<version>.zip   the Mac host (the architecture of this Mac)
#   unafk-android-<version>.apk      the phone app
#   unafk-quest-<version>.apk        the Meta Quest headset app
#   SHA256SUMS
#
#   UNAFK_KEYSTORE=… UNAFK_KEYSTORE_PASSWORD=… scripts/release.sh 0.1.0
#
# The APKs are signed with that keystore (see build.gradle.kts). Android only
# installs an update over a copy signed with the same key, so every release
# has to use the same one. Nothing is uploaded: publishing is a separate step.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/release.sh <version>}"
: "${UNAFK_KEYSTORE:?set UNAFK_KEYSTORE to the release keystore}"
: "${UNAFK_KEYSTORE_PASSWORD:?set UNAFK_KEYSTORE_PASSWORD}"
[ -f "$UNAFK_KEYSTORE" ] || { echo "no keystore at $UNAFK_KEYSTORE" >&2; exit 1; }
. ./env.sh

OUT=build/release
rm -rf "$OUT"
mkdir -p "$OUT"

scripts/build-bridge.sh
./gradlew --quiet :android:assembleDirectRelease :app:assembleRelease
cp android/build/outputs/apk/direct/release/android-direct-release.apk "$OUT/unafk-android-$VERSION.apk"
cp app/build/outputs/apk/release/app-release.apk "$OUT/unafk-quest-$VERSION.apk"
# A release must not go out unsigned or signed with a debug key.
APKSIGNER=$(ls "$ANDROID_HOME"/build-tools/*/apksigner | sort -V | tail -1)
for apk in "$OUT"/*.apk; do
    "$APKSIGNER" verify --print-certs "$apk" | grep -q "CN=Android Debug" \
        && { echo "$apk is signed with a debug key" >&2; exit 1; }
    "$APKSIGNER" verify "$apk"
done

scripts/build-host.sh
codesign --verify --deep --strict build/unafk-host.app
ditto -c -k --keepParent build/unafk-host.app "$OUT/unafk-host-macos-$VERSION.zip"

(cd "$OUT" && shasum -a 256 unafk-* > SHA256SUMS && cat SHA256SUMS)
echo "release $VERSION is in $OUT"
