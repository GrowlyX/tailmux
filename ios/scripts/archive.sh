#!/bin/sh
# Archives the iOS app for App Store Connect, and checks the archive first.
#
#   ios/scripts/archive.sh --check     # unsigned archive, for CI
#   ios/scripts/archive.sh             # signed .ipa in build/export
#   ios/scripts/archive.sh --upload    # signed, sent to App Store Connect
#
# VERSION and BUILD_NUMBER set the version. Signing uses the team in
# Signing.local.xcconfig, and Xcode's account or the API key in ASC_KEY_PATH,
# ASC_KEY_ID and ASC_ISSUER_ID.
set -eu

# The key's path is relative to where the script was called.
case "${ASC_KEY_PATH:-}" in
  "" | /*) ;;
  *) ASC_KEY_PATH=$PWD/$ASC_KEY_PATH ;;
esac
cd "$(dirname "$0")/.."

fail() { echo "archive: $*" >&2; exit 1; }

case "${1:-}" in
  --check) mode=check ;;
  --upload) mode=upload ;;
  "") mode=export ;;
  *) fail "unknown option $1" ;;
esac

build=${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}
archive=build/Tailmux.xcarchive
# A check must not replace a signed archive.
[ "$mode" != check ] || archive=build/check/Tailmux.xcarchive

xcodegen generate -q

setting() {
  xcodebuild -project Tailmux.xcodeproj -target Tailmux -configuration Release \
    -showBuildSettings 2>/dev/null | sed -n "s/^ *$1 = //p" | head -1
}
version=${VERSION:-$(setting MARKETING_VERSION)}
team=$(setting DEVELOPMENT_TEAM)
group=$(setting TAILMUX_APP_GROUP)

echo "$version" | grep -Eq '^[0-9]+(\.[0-9]+){0,2}$' || fail "VERSION must look like 1.2.3, not '$version'"
echo "$build" | grep -Eq '^[0-9]+(\.[0-9]+){0,2}$' || fail "BUILD_NUMBER must be numeric, not '$build'"

set --
if [ "$mode" = check ]; then
  set -- CODE_SIGNING_ALLOWED=NO
else
  [ -n "$team" ] || fail "set DEVELOPMENT_TEAM in ios/Signing.local.xcconfig"
  set -- -allowProvisioningUpdates
  if [ -n "${ASC_KEY_PATH:-}" ]; then
    [ -f "$ASC_KEY_PATH" ] || fail "no API key at $ASC_KEY_PATH"
    set -- "$@" -authenticationKeyPath "$ASC_KEY_PATH" \
      -authenticationKeyID "${ASC_KEY_ID:?set ASC_KEY_ID}" \
      -authenticationKeyIssuerID "${ASC_ISSUER_ID:?set ASC_ISSUER_ID}"
  fi
fi

# A release always gets a fresh core, so it can't ship an old one.
if [ "$mode" != check ] || [ ! -d build/TailmuxCore.xcframework ]; then
  scripts/build-core.sh
fi

echo "archive: $version ($build)"
rm -rf "$archive"
[ "$mode" = check ] || rm -rf build/export
xcodebuild -project Tailmux.xcodeproj -scheme Tailmux -configuration Release \
  -derivedDataPath build -destination "generic/platform=iOS" \
  -archivePath "$archive" "$@" \
  MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
  archive -quiet

plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist"; }

app=$archive/Products/Applications/Tailmux.app
[ -d "$app/PlugIns/TailmuxTunnel.appex" ] || fail "the packet tunnel is missing"
id=$(plist "$app" CFBundleIdentifier)
for bundle in "$app" "$app"/PlugIns/*.appex; do
  name=$(basename "$bundle")
  found="$(plist "$bundle" CFBundleShortVersionString) ($(plist "$bundle" CFBundleVersion))"
  [ "$found" = "$version ($build)" ] || fail "$name is $found, not $version ($build)"
  case "$(plist "$bundle" CFBundleIdentifier)" in
    "$id" | "$id".*) ;;
    *) fail "$name's bundle ID doesn't start with $id" ;;
  esac
  archs=$(lipo -archs "$bundle/$(plist "$bundle" CFBundleExecutable)")
  [ "$archs" = arm64 ] || fail "$name is built for $archs"
  # App Store Connect refuses a build that doesn't say why it uses these APIs.
  [ -f "$bundle/PrivacyInfo.xcprivacy" ] || fail "$name has no privacy manifest"
  if [ "$mode" != check ]; then
    rights=$(codesign -d --entitlements - --xml "$bundle" 2>/dev/null)
    for right in packet-tunnel-provider "$group"; do
      echo "$rights" | grep -qF "<string>$right</string>" || fail "$name isn't signed for $right"
    done
  fi
done
echo "archive: ios/$archive is good"
[ "$mode" != check ] || exit 0

destination=export
[ "$mode" != upload ] || destination=upload
options=build/ExportOptions.plist
rm -f "$options"
plutil -create xml1 "$options"
plutil -insert method -string app-store-connect "$options"
plutil -insert destination -string "$destination" "$options"
plutil -insert teamID -string "$team" "$options"
plutil -insert signingStyle -string automatic "$options"
# Keep the number the archive was checked with.
plutil -insert manageAppVersionAndBuildNumber -bool NO "$options"
xcodebuild -exportArchive -archivePath "$archive" -exportPath build/export \
  -exportOptionsPlist "$options" "$@"
