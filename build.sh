#!/bin/bash
set -eu -o pipefail
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=14.0
export AIR_MODULES="${AIR_MODULES:-node_modules}"
if [ ! -x "$AIR_MODULES/.bin/esbuild" ]; then npm ci --no-audit --no-fund; fi
out="${1:-build}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/AirControl.XXXXXXXX")"
app="$scratch/AirControl.app"
resources="$app/Contents/Resources"
mkdir -p "$resources" "$app/Contents/MacOS" "$scratch/App.iconset"
bash bundle.sh "$resources/Site"
cp Host/Info.plist "$app/Contents/Info.plist"
xcrun swift Design/Icon.swift "$scratch/App.iconset"
iconutil -c icns "$scratch/App.iconset" -o "$resources/AirControl.icns"
archs="${AIR_ARCHS:-$(uname -m)}"
slices=()
for arch in $archs; do
  case "$arch" in
    arm64|x86_64) ;;
    *) echo "Unsupported architecture $arch" >&2; exit 1 ;;
  esac
  xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx14.0" -module-name AirControl Host/*.swift -o "$scratch/$arch"
  slices+=("$scratch/$arch")
done
xcrun lipo -create "${slices[@]}" -output "$app/Contents/MacOS/AirControl"
bash Tools/Lancert/build.sh "$app" "$scratch" $archs
bash Tools/Away/build.sh "$app" "$scratch" $archs
bash Tools/build-helper.sh WiFi WiFi "$app" "$scratch" $archs
# Local identity selection stays in this checkout's .git/config. Distribution
# builds opt out and use only an explicit Developer ID or an ad hoc signature.
identity="${SIGN_IDENTITY:-}"
timestamp=--timestamp
if [ -z "$identity" ]; then
  timestamp=--timestamp=none
  if [ "${AIRCONTROL_DISTRIBUTION:-0}" != 1 ] && [ "$(git rev-parse --show-toplevel 2>/dev/null || true)" = "$PWD" ]; then
    identity="$(git config --local --get aircontrol.developmentIdentity || true)"
  fi
fi
if [ -z "$identity" ]; then
  echo "Ad hoc build. Changing the binary can require new Accessibility approval." >&2
  identity=-
fi
codesign --force --sign "$identity" --options runtime "$timestamp" "$app/Contents/Helpers/lancert"
codesign --force --sign "$identity" --options runtime "$timestamp" "$app/Contents/Helpers/AirControlAway"
codesign --force --sign "$identity" --options runtime "$timestamp" "$app/Contents/Helpers/AirControlWiFi"
bash Tools/PhoneMic/build.sh "$resources" "$scratch/PhoneMic" "$identity" "$timestamp" $archs
codesign --force --sign "$identity" --options runtime "$timestamp" "$app"
codesign --verify --all-architectures --strict --deep "$app"

previous="$out/AirControl.app"
if [ -e "$previous" ]; then
  # A valid signature alone does not ensure macOS recognizes this as an update.
  # Check the old app's designated requirement before replacing a signed build.
  old_requirement="$(codesign -dr - "$previous" 2>&1 | sed -n 's/^designated => //p')"
  if [ -n "$old_requirement" ] && [[ "$old_requirement" != cdhash* ]]; then
    if ! codesign --verify --all-architectures -R="$old_requirement" "$app"; then
      echo "Signing identity changed. Keeping the existing app to preserve its permissions." >&2
      echo "Use the previous certificate or choose a different output folder." >&2
      exit 1
    fi
  fi
  echo "Moving the previous build to $scratch/Previous.bundle"
  mv "$previous" "$scratch/Previous.bundle"
fi
mv "$app" "$previous"
echo "Built $previous"
