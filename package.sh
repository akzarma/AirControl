#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="${1:-build}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/AirControlDisk.XXXXXXXX")"
export AIR_ARCHS="${AIR_ARCHS:-arm64 x86_64}"
# Keep packaging separate from the user's locally signed, approved build.
AIRCONTROL_DISTRIBUTION=1 bash build.sh "$stage/build"
if [ -n "${SIGN_IDENTITY:-}" ]; then
  if ! codesign -dv --verbose=2 "$stage/build/AirControl.app" 2>&1 | grep '^Authority=Developer ID Application:' >/dev/null; then
    echo "For distribution, use a Developer ID Application certificate." >&2
    exit 1
  fi
fi
mkdir -p "$stage/disk"
ditto --noextattr --norsrc "$stage/build/AirControl.app" "$stage/disk/AirControl.app"
ln -s /Applications "$stage/disk/Applications"
codesign --verify --strict --deep --all-architectures "$stage/disk/AirControl.app"
# Every installer must carry the helper and license files, never the
# build machine's account, certificates, registrations or pairing data.
contents="$stage/disk/AirControl.app/Contents"
test -s "$contents/Resources/AirControlMic.pkg"
test -s "$contents/Resources/PhoneMic-Licenses.txt"
test -x "$contents/Helpers/AirControlAway"
test -s "$contents/Resources/Tailscale-Licenses.txt"
for arch in $AIR_ARCHS; do xcrun lipo "$contents/Helpers/AirControlAway" -verify_arch "$arch"; done
test -x "$contents/Helpers/lancert"
test -s "$contents/Resources/Lancert-Licenses.txt"
for arch in $AIR_ARCHS; do xcrun lipo "$contents/Helpers/lancert" -verify_arch "$arch"; done
if find "$contents" \( -iname '*.pem' -o -iname '*.key' -o -iname '*.p12' -o -name Tailnet -o -name tailscaled.state -o -name AutomaticHTTPS -o -name AirControl.json -o -name VoiceIdentity.json \) -print | grep .; then
  echo "Refusing to package runtime settings." >&2
  exit 1
fi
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
