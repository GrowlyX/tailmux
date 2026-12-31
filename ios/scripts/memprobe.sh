#!/bin/sh
# Measures the core's memory in a booted simulator, joined to three lab
# tailnets. usage: ios/scripts/memprobe.sh [idle devices per tailnet] [probe flags...]
# For comparing builds only: docs/ios-device-test.md has the test on an iPhone.
# TAGS adds Go build tags, OUT keeps the binary and the lab's log.
set -eu
out=${OUT:-$(mktemp -d)}
mkdir -p "$out"
out=$(cd "$out" && pwd)
cd "$(dirname "$0")/../.."
peers=${1:-300}
[ $# -gt 0 ] && shift
sysroot=$(xcrun --sdk iphonesimulator --show-sdk-path)
flags="-isysroot $sysroot -target arm64-apple-ios17.0-simulator"
CGO_ENABLED=1 GOOS=ios GOARCH=arm64 CC=$(xcrun --sdk iphonesimulator -f clang) \
  CGO_CFLAGS=$flags CGO_LDFLAGS=$flags \
  go build -tags "memprobe ${TAGS:-}" -trimpath -ldflags "-s -w" -o "$out/memprobe" ./ios/core
go test -c -o "$out/lab" ./internal/mux

rm -f "$out/lab.json" "$out/lab.json.ready"
(cd internal/mux && TAILMUX_LAB=$out/lab.json TAILMUX_LAB_PEERS=$peers exec "$out/lab" -test.run 'TestLab$' -test.timeout 0) > "$out/lab.log" 2>&1 &
lab=$!
trap 'kill $lab 2>/dev/null' EXIT
until [ -e "$out/lab.json.ready" ]; do
  kill -0 $lab || { cat "$out/lab.log"; exit 1; }
  sleep 1
done
xcrun simctl spawn "${SIMULATOR:-booted}" "$out/memprobe" -config "$out/lab.json" "$@"
