#!/bin/sh
# Runs the UI tests on a simulator against the lab, recording each test
# to build/e2e/<test>.mp4. The simulator shares the Mac's loopback, so it
# reaches the lab's control servers and the lab daemon directly.
#
#   TAILMUX_LAB=/tmp/lab.json go test ./internal/mux -run 'TestLab$' -timeout 0 &
#   tailmux up -config /tmp/lab.json &
#   ios/scripts/e2e.sh [test ...]      # default: every test
set -eu
cd "$(dirname "$0")/.."
lab=${LAB_CONFIG:-/tmp/lab.json}
device=${SIM_DEVICE:-iPhone 18 Pro}
mac_api=${MAC_API:-127.0.0.1:21056}
tests=${*:-testOnThisIPhone testFiles testRemoveEveryTailnet testOnMyMac}

[ -f "$lab" ] || { echo "no lab config at $lab (set LAB_CONFIG)" >&2; exit 1; }
curl -sf "http://$mac_api/status" >/dev/null || { echo "no lab daemon at $mac_api" >&2; exit 1; }
url() { python3 -c 'import json,sys; print({t["name"]: t["control_url"] for t in json.load(open(sys.argv[1]))["tailnets"]}[sys.argv[2]])' "$lab" "$1"; }
alpha=$(url alpha)
bravo=$(url bravo)

scripts/build-core.sh # always: the tests are about this checkout, and it is quick when nothing changed
xcodegen generate -q
udid=$(xcrun simctl list devices available | grep -F "$device (" | head -1 | grep -oE '[0-9A-F-]{36}')
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b >/dev/null
xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4

xcodebuild -project Tailmux.xcodeproj -scheme Tailmux -derivedDataPath build \
  -destination "id=$udid" build-for-testing -quiet

mkdir -p build/e2e
status=0
for t in $tests; do
  # simctl can't always write outside the user's temp space; record
  # there and move it.
  tmp=$(mktemp -d)/$t.mp4
  xcrun simctl io "$udid" recordVideo --codec h264 --force "$tmp" >/dev/null 2>&1 &
  rec=$!
  sleep 2
  TEST_RUNNER_LAB_ALPHA=$alpha TEST_RUNNER_LAB_BRAVO=$bravo TEST_RUNNER_MAC_API=$mac_api \
    TEST_RUNNER_E2E_PAUSE=${E2E_PAUSE:-1} \
    xcodebuild -project Tailmux.xcodeproj -scheme Tailmux -derivedDataPath build \
    -destination "id=$udid" test-without-building -only-testing "TailmuxUITests/EndToEndTests/$t" \
    -resultBundlePath "build/e2e/$t-$(date +%s).xcresult" >"build/e2e/$t.log" 2>&1 || status=$?
  kill -INT $rec 2>/dev/null || true
  wait $rec || true
  mv "$tmp" "build/e2e/$t.mp4"
  grep -E "Test Case .*(passed|failed)|error:" "build/e2e/$t.log" || true
  echo "recording: build/e2e/$t.mp4"
done
exit $status
