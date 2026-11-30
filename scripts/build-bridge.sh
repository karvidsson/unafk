#!/usr/bin/env bash
# Compile tsbridge (Go, embeds Tailscale) into app/libs/tsbridge.aar.
# Needs: Go, gomobile + gobind on PATH, a JDK, the Android SDK and an NDK.
set -euo pipefail
cd "$(dirname "$0")/../tsbridge"
: "${ANDROID_HOME:?set ANDROID_HOME to the Android SDK}"
: "${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME to an NDK inside the SDK}"
mkdir -p ../app/libs
gomobile bind -target=android/arm64 -androidapi 29 -ldflags="-s -w -extldflags=-Wl,-z,max-page-size=16384" \
    -o ../app/libs/tsbridge.aar .
