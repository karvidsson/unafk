#!/usr/bin/env bash
# Build a signed Google Play bundle and its local QA APK. Nothing is uploaded.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${UNAFK_KEYSTORE:?set UNAFK_KEYSTORE to the existing release keystore}"
: "${UNAFK_KEYSTORE_PASSWORD:?set UNAFK_KEYSTORE_PASSWORD}"
. ./env.sh
scripts/build-bridge.sh
./gradlew :android:bundlePlayRelease :android:assemblePlayRelease :android:lintPlayRelease
OUT=build/play-release
mkdir -p "$OUT"
cp android/build/outputs/bundle/playRelease/android-play-release.aab "$OUT/unafk-android-play.aab"
cp android/build/outputs/apk/play/release/android-play-release.apk "$OUT/unafk-android-play-qa.apk"
APKSIGNER="$ANDROID_HOME/build-tools/36.0.0/apksigner"
"$APKSIGNER" verify --print-certs "$OUT/unafk-android-play-qa.apk" > "$OUT/signature.txt"
if grep -q "CN=Android Debug" "$OUT/signature.txt"; then
    echo "Refusing a debug-signed Play artifact" >&2
    exit 1
fi
(cd "$OUT" && shasum -a 256 ./*.aab ./*.apk > SHA256SUMS)
echo "Play bundle and local QA APK: $OUT"
