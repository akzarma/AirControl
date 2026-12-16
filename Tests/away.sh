#!/bin/bash
# Opt-in integration test. Uses this Mac's existing personal Tailscale
# connection and HTTPS certificate. Do not run alongside an active Away host.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/AirAway.XXXXXXXX")"
echo "Away test in $stage"
bash bundle.sh "$stage/Site"
mkdir -p "$stage/Contents/Resources"
bash Tools/Away/build.sh "$stage" "$stage" "$(uname -m)"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx15.0" \
  -D AIRCONTROL_TEST -D MEMORY_MIC -D AIRCONTROL_AWAY_TEST \
  Host/{AppModel,AutomaticHTTPS,Away,Brightness,Controls,FlowInput,Keyboard,LAN,NearbyLink,NearbyHost,Pairing,Playback,PointerStream,ScreenView,SkydiveInput,VoiceBridge,VoiceIdentity,WiFiRoute,YouTube}.swift \
  Tests/VoiceHost.swift \
  -o "$stage/TestAway"
exec python3 Tests/Away.py "$stage"
