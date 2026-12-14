#!/bin/bash
# Only a disposable simulator and a loopback test host. No system controls.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(mktemp -d "${TMPDIR:-/tmp}/AirNearby.XXXXXXXX")"
mkdir "$root/mac"
echo "Nearby simulator test in $root"
device=""
cleanup() {
  touch "$root/mac/stop"
  if [ -n "$device" ]; then
    xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
    xcrun simctl delete "$device" || true
  fi
}
trap cleanup EXIT
waitFor() {
  for n in {1..240}; do
    if [ -e "$root/mac/$1" ]; then return; fi
    sleep .1
  done
  echo "Timed out waiting for $1"
  exit 1
}
launch() {
  SIMCTL_CHILD_NEARBY_FIXTURE="$(cat "$root/mac/endpoint")" \
    xcrun simctl launch "$device" app.aircontrol.nearby
}
xcrun swiftc -swift-version 5 -D AIRCONTROL_TEST Host/{NearbyHost,NearbyLink,LAN,PointerStream,Pairing}.swift \
  Tests/NearbyFixture.swift -o "$root/host"
"$root/host" "$root/mac" >"$root/host.log" 2>&1 &
device="$(xcrun simctl create 'AirControl Nearby QA' com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro)"
xcrun simctl boot "$device"
xcodebuild -project iPhone/AirControlNearby.xcodeproj -scheme AirControlNearby -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$root/Derived" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=AIRCONTROL_FIXTURE build >"$root/build.log"
xcrun simctl bootstatus "$device" -b >"$root/boot.log"
xcrun simctl install "$device" "$root/Derived/Build/Products/Debug-iphonesimulator/AirControlNearby.app"
waitFor endpoint
launch
waitFor pending
test ! -e "$root/mac/connected"
touch "$root/mac/approve"
waitFor connected
mv "$root/mac/pending" "$root/firstJoin"
touch "$root/mac/interrupt"
for n in {1..50}; do
  if [ ! -e "$root/mac/interrupt" ]; then break; fi
  sleep .1
done
test ! -e "$root/mac/interrupt"
mv "$root/mac/connected" "$root/firstConnection"
waitFor connected
test ! -e "$root/mac/pending"
xcrun simctl terminate "$device" app.aircontrol.nearby
mv "$root/mac/endpoint" "$root/firstEndpoint"
touch "$root/mac/drop"
waitFor endpoint
mv "$root/mac/connected" "$root/reconnected"
launch
waitFor connected
test ! -e "$root/mac/pending"
echo 'PASS · Nearby approval, foreground recovery and relaunch on another endpoint without a second approval'
