#!/bin/bash
# Build inside the main app. No package manager or Go runtime on the user's Mac.
set -euo pipefail
cd "$(dirname "$0")/$1"
helper="$1"
notice="$2"
shift 2
app="$1"
stage="$2"
shift 2
export CGO_ENABLED=0 GOOS=darwin GOWORK=off
command -v go >/dev/null || { echo "Building AirControl requires Go with automatic toolchain selection." >&2; exit 1; }
mkdir -p "$app/Contents/Helpers"
parts=()
for arch in "$@"; do
  case "$arch" in
    arm64) cpu=arm64 ;;
    x86_64) cpu=amd64 ;;
    *) exit 1 ;;
  esac
  GOARCH="$cpu" go build -mod=readonly -trimpath -buildvcs=false \
    -ldflags "-s -w" \
    -o "$stage/${helper}-$arch" .
  parts+=("$stage/${helper}-$arch")
done
go mod verify
xcrun lipo -create "${parts[@]}" -output "$app/Contents/Helpers/AirControl${helper}"
# Ship notices for the actual linked modules and the Go standard library.
license="$app/Contents/Resources/${notice}-Licenses.txt"
{ echo "Go standard library"; cat "$(go env GOROOT)/LICENSE"; } > "$license"
go list -mod=readonly -deps -f '{{if .Module}}{{if not .Module.Main}}{{.Module.Dir}}{{end}}{{end}}' . | sort -u |
  while IFS= read -r dir; do
    if [ -n "$dir" ]; then
      printf '\n%s\n' "$(basename "$dir")"
      file="$dir/LICENSE"
      if [ ! -f "$file" ]; then file="$dir/LICENSE.txt"; fi
      if [ ! -f "$file" ]; then file="$dir/LICENSE.md"; fi
      cat "$file"
      if [ -f "$dir/NOTICE" ]; then cat "$dir/NOTICE"; fi
    fi
  done >> "$license"
