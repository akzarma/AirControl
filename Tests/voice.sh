#!/bin/bash
set -eu -o pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/AirVoice.XXXXXXXX")"
echo "Voice test in $stage"
bash bundle.sh "$stage/Site"
target="$(uname -m)-apple-macosx15.0"
flags=(-D AIRCONTROL_TEST)
case "${1:-}" in
  --interruptions|--connections) flags+=(-D MEMORY_MIC) ;;
esac
xcrun swiftc -swift-version 5 -target "$target" "${flags[@]}" Host/{LAN,PointerStream,Pairing,FlowInput,VoiceBridge,VoiceIdentity,SkydiveInput}.swift Tests/VoiceHost.swift -o "$stage/Voice"
"$stage/Voice" --playout
if [ "${1:-}" = "--connections" ]; then exec python3 Tests/Connections.py "$stage"; fi
if [ "${1:-}" = "--interruptions" ]; then exec python3 Tests/Interruptions.py "$stage"; fi
xcrun swiftc -swift-version 5 -target "$target" -parse-as-library Host/{Pairing,VoiceBridge,FlowInput}.swift Tests/Receiver.swift -o "$stage/Receiver"
python3 Tests/Voice.py "$stage"
