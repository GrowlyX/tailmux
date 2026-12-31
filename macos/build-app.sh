#!/bin/sh
# Builds tailmux.app: the menu bar app with the tailmux daemon and CLI inside.
# usage: macos/build-app.sh [out-dir] [version]
# A release build also sets these variables:
#   CODESIGN_IDENTITY   the certificate to sign with (default: ad-hoc)
#   SPARKLE_FEED_URL    where the app looks for updates (default: nowhere)
#   SPARKLE_PUBLIC_KEY  the key that verifies those updates
set -eu
unset CDPATH # with it, cd may go elsewhere and print the path
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here/build}
version=${2:-0.0.0-dev}
mkdir -p "$out"
out=$(cd "$out" && pwd) # the build changes directory

app="$out/tailmux.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"

slices=$(mktemp -d)
trap 'rm -rf "$slices"' EXIT
cd "$here/TailmuxBar"
for target in arm64:arm64 x86_64:amd64; do
  arch=${target%:*}
  swift build -c release --arch "$arch"
  products=$(swift build -c release --arch "$arch" --show-bin-path)
  cp "$products/TailmuxBar" "$slices/TailmuxBar-$arch"
  CGO_ENABLED=0 GOOS=darwin GOARCH=${target#*:} go build -C "$here/.." -trimpath \
    -ldflags "-s -w -X main.version=${version#v}" -o "$slices/tailmux-$arch" ./cmd/tailmux
done
for name in TailmuxBar tailmux; do
  lipo -create "$slices/$name-arm64" "$slices/$name-x86_64" -output "$app/Contents/MacOS/$name"
done
sparkle="$app/Contents/Frameworks/Sparkle.framework"
ditto "$products/Sparkle.framework" "$sparkle"
cp "$here/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns" # from macos/icon.py
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>tailmux</string>
  <key>CFBundleDisplayName</key><string>tailmux</string>
  <key>CFBundleIdentifier</key><string>com.github.growlyx.tailmux.bar</string>
  <key>CFBundleExecutable</key><string>TailmuxBar</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${version#v}</string>
  <key>CFBundleVersion</key><string>${version#v}</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><true/>
  <key>SUScheduledCheckInterval</key><integer>21600</integer>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST
if [ -n "${SPARKLE_FEED_URL:-}" ]; then
  plutil -insert SUFeedURL -string "$SPARKLE_FEED_URL" "$app/Contents/Info.plist"
  plutil -insert SUPublicEDKey -string "${SPARKLE_PUBLIC_KEY:?}" "$app/Contents/Info.plist"
fi

# The hardened runtime, which notarization needs, rejects ad-hoc frameworks.
identity=${CODESIGN_IDENTITY:--}
release_options=
if [ "$identity" != - ]; then release_options="--options runtime --timestamp"; fi
sign() {
  # shellcheck disable=SC2086
  codesign --force --sign "$identity" $release_options "$@"
}
# Inside out, as in https://sparkle-project.org/documentation/sandboxing/#code-signing
sign "$sparkle/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
sign "$sparkle/Versions/B/Autoupdate"
sign "$sparkle/Versions/B/Updater.app"
sign "$sparkle"
sign "$app/Contents/MacOS/tailmux"
sign "$app"
codesign --verify --deep --strict "$app"
echo "$app"
