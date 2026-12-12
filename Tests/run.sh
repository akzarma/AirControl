#!/bin/bash
set -eu -o pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/AirControlTests.XXXXXXXX")"
echo "Temporary test data in $stage"
xcrun swiftc -swift-version 5 Host/Pairing.swift Host/Keyboard.swift Host/Playback.swift Host/YouTube.swift Host/FlowInput.swift Tests/Native.swift -o "$stage/NativeChecks"
"$stage/NativeChecks"
bash bundle.sh "$stage/Site"
xcrun swiftc -D AIRCONTROL_TEST -swift-version 5 Host/LAN.swift Host/PointerStream.swift Host/Pairing.swift Tests/TestHost.swift -o "$stage/Simulator"
python3 Tests/Remote.py "$stage"
