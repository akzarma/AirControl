#!/bin/bash
set -eu -o pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/AirVoice.XXXXXXXX")"
echo "Voice test in $stage"
bash bundle.sh "$stage/Site"
target="$(uname -m)-apple-macosx15.0"
xcrun swiftc -swift-version 5 -target "$target" -D AIRCONTROL_TEST Host/{LAN,PointerStream,Pairing,FlowInput,VoiceBridge,VoiceIdentity}.swift Tests/VoiceHost.swift -o "$stage/Voice"
xcrun swiftc -swift-version 5 -target "$target" -parse-as-library Tests/Receiver.swift -o "$stage/Receiver"
python3 Tests/Voice.py "$stage"
