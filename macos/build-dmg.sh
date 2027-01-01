#!/bin/sh
# Puts tailmux.app into a disk image, next to a link to /Applications.
# usage: macos/build-dmg.sh <tailmux.app> <out.dmg>
set -eu
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto "$1" "$stage/tailmux.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname tailmux -srcfolder "$stage" -format UDZO -ov "$2"
