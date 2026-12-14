#!/bin/bash
set -eu -o pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/AirControlTests.XXXXXXXX")"
echo "Temporary test data in $stage"
node Tests/Roaming.mjs
node Tests/Updates.mjs
node Tests/SignIn.mjs
xcrun swiftc -swift-version 5 Host/Pairing.swift Host/Keyboard.swift Host/Playback.swift Host/YouTube.swift Host/FlowInput.swift Tests/Native.swift -o "$stage/NativeChecks"
"$stage/NativeChecks"
xcrun swiftc -swift-version 5 Host/{LAN,PointerStream,Pairing,AutomaticHTTPS}.swift Tests/HTTPSChecks.swift -o "$stage/HTTPSChecks"
"$stage/HTTPSChecks" "$stage"
bash bundle.sh "$stage/Site"
xcrun swiftc -D AIRCONTROL_TEST -swift-version 5 Host/LAN.swift Host/PointerStream.swift Host/Pairing.swift Tests/TestHost.swift -o "$stage/Simulator"
python3 Tests/Remote.py "$stage"
xcrun swiftc -D AIRCONTROL_TEST -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
  Host/{LAN,Pairing,PointerStream,ScreenView}.swift Tests/ScreenHost.swift -o "$stage/ScreenHost"
python3 Tests/Screen.py "$stage"
