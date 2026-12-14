#!/bin/bash
# Real Apple WebKit, disposable data, no user controls. Requires UDP 8431
# to be free on this LAN, and WebKit with WebTransport support.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/AirWiFi.XXXXXXXX")"
echo "Wi-Fi test in $stage"
bash bundle.sh "$stage/Site"
"${AIR_MODULES:-node_modules}/.bin/esbuild" Tests/WiFi.mjs --bundle --format=esm --target=safari17 --outfile="$stage/Site/app.js"
(cd Tools/WiFi && CGO_ENABLED=0 go build -mod=readonly -o "$stage/WiFi" .)
xcrun swiftc -swift-version 5 -D AIRCONTROL_TEST -target "$(uname -m)-apple-macosx15.0" \
  Host/{WiFiRoute,Pairing,LAN,PointerStream,VoiceIdentity}.swift Tests/WiFiHost.swift -o "$stage/Probe"
exec "$stage/Probe" "$stage" "$stage/WiFi"
