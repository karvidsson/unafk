#!/usr/bin/env bash
# Offer the built headset and Android apps through the host on this Mac. Each
# app's "Update app" button installs the copy offered here when it differs
# from the installed one, so new versions need no USB cable.
set -euo pipefail
cd "$(dirname "$0")/.."
DEST="$HOME/Library/Application Support/unafk"
mkdir -p "$DEST"
# publish <built apk> <name the host serves it under>
publish() {
    [ -f "$1" ] || { echo "not built, skipped: $1" >&2; return; }
    cp "$1" "$DEST/$2.tmp"
    mv "$DEST/$2.tmp" "$DEST/$2"
    echo "published $2 $(shasum -a 256 "$DEST/$2" | cut -c1-12)…"
}
publish app/build/outputs/apk/debug/app-debug.apk unafk-quest.apk
publish android/build/outputs/apk/debug/android-debug.apk unafk-android.apk
