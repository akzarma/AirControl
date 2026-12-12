#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="${1:-build}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/AirControlDisk.XXXXXXXX")"
export AIR_ARCHS="${AIR_ARCHS:-arm64 x86_64}"
bash build.sh "$out"
mkdir -p "$stage/disk"
ditto --noextattr --norsrc "$out/AirControl.app" "$stage/disk/AirControl.app"
ln -s /Applications "$stage/disk/Applications"
codesign --verify --strict --deep "$stage/disk/AirControl.app"
hdiutil create -quiet -ov -fs HFS+ -format UDZO -volname AirControl -srcfolder "$stage/disk" "$stage/AirControl.dmg"
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$stage/AirControl.dmg"
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    xcrun notarytool submit "$stage/AirControl.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$stage/AirControl.dmg"
    xcrun stapler validate "$stage/AirControl.dmg"
  fi
fi
hdiutil verify -quiet "$stage/AirControl.dmg"
mv "$stage/AirControl.dmg" "$out/AirControl.dmg"
cd "$out"
shasum -a 256 AirControl.dmg > AirControl.dmg.sha256
echo "Disk image and checksum in $out"
