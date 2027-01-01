#!/bin/sh
# Builds ios/core (tailmux's Go daemon as a C library) for iPhone and the
# simulator, as ios/build/TailmuxCore.xcframework.
set -eu
cd "$(dirname "$0")/.."
out=build/core
min=17.0
version=${VERSION:-$(git describe --tags --always 2>/dev/null || echo dev)}
rm -rf "$out" build/TailmuxCore.xcframework
mkdir -p "$out"

build() { # sdk target-suffix
  sdk=$1
  dir="$out/$sdk"
  mkdir -p "$dir"
  sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
  target="arm64-apple-ios$min$2"
  echo "core: $sdk"
  CGO_ENABLED=1 GOOS=ios GOARCH=arm64 \
    CC="$(xcrun --sdk "$sdk" -f clang)" \
    CGO_CFLAGS="-isysroot $sysroot -target $target -fembed-bitcode=off" \
    CGO_LDFLAGS="-isysroot $sysroot -target $target" \
    go build -buildmode=c-archive -trimpath \
      -ldflags "-s -w -X github.com/GrowlyX/tailmux/internal/mux.Version=$version" \
      -o "$dir/libtailmux.a" ./core
  rm -f "$dir/libtailmux.h" # the hand-written include/tailmux.h is the interface
}

build iphoneos ""
build iphonesimulator "-simulator"

xcodebuild -create-xcframework \
  -library "$out/iphoneos/libtailmux.a" -headers core/include \
  -library "$out/iphonesimulator/libtailmux.a" -headers core/include \
  -output build/TailmuxCore.xcframework >/dev/null
echo "core: build/TailmuxCore.xcframework"
