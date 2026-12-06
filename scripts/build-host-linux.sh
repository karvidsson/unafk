#!/usr/bin/env bash
# Build the Linux host for a release: one static program per processor type,
# packed as <out>/unafk-host-linux-<arch>.tar.gz. Works from macOS or Linux;
# the Linux host has no C in it.
#
#   scripts/build-host-linux.sh [out-dir]          (default build/release)
#
# To build and run it on the computer in front of you instead, use
# scripts/install-host-linux.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${1:-build/release}
mkdir -p "$OUT" build/host-linux
OUT=$(cd "$OUT" && pwd)
for arch in amd64 arm64; do
    dir=build/host-linux/$arch
    rm -rf "$dir"
    mkdir -p "$dir"
    (cd host && CGO_ENABLED=0 GOOS=linux GOARCH=$arch go build -trimpath -ldflags "-s -w" -o "../$dir/unafk-host" .)
    cp LICENSE "$dir/"
    COPYFILE_DISABLE=1 tar -czf "$OUT/unafk-host-linux-$arch.tar.gz" -C "$dir" unafk-host LICENSE
    echo "built $OUT/unafk-host-linux-$arch.tar.gz"
done
