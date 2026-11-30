#!/usr/bin/env bash
# Offer the built headset app to headsets through the host on this Mac. A
# headset that connects sees an "Update app" button when its installed copy
# differs, so new versions need no USB cable.
set -euo pipefail
cd "$(dirname "$0")/.."
APK=app/build/outputs/apk/debug/app-debug.apk
[ -f "$APK" ] || { echo "build the app first: ./gradlew assembleDebug" >&2; exit 1; }
DEST="$HOME/Library/Application Support/QuestRemoteHost"
mkdir -p "$DEST"
cp "$APK" "$DEST/quest-remote.apk.tmp"
mv "$DEST/quest-remote.apk.tmp" "$DEST/quest-remote.apk"
echo "published $(shasum -a 256 "$DEST/quest-remote.apk" | cut -c1-12)…"
