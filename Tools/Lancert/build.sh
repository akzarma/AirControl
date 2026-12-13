#!/bin/bash
# Build inside the main app. No package manager or Go runtime on the user's Mac.
set -euo pipefail
cd "$(dirname "$0")"
app="$1"
stage="$2"
shift 2
export CGO_ENABLED=0 GOOS=darwin GOWORK=off
module=go.lucor.dev/lancert-cli
pkg="$module/cmd/lancert"
command -v go >/dev/null || { echo "Building AirControl requires Go with automatic toolchain selection." >&2; exit 1; }
version=$(go list -mod=readonly -m -f '{{.Version}}' "$module")
mkdir -p "$app/Contents/Helpers"
parts=()
for arch in "$@"; do
  case "$arch" in
    arm64) cpu=arm64 ;;
    x86_64) cpu=amd64 ;;
    *) exit 1 ;;
  esac
  GOARCH="$cpu" go build -mod=readonly -trimpath -buildvcs=false \
    -ldflags "-s -w -X $module/internal/cli.Version=$version" \
    -o "$stage/lancert-$arch" "$pkg"
  parts+=("$stage/lancert-$arch")
done
go mod verify
xcrun lipo -create "${parts[@]}" -output "$app/Contents/Helpers/lancert"
# Ship notices for the actual linked modules and the Go standard library.
license="$app/Contents/Resources/Lancert-Licenses.txt"
{ echo "Go standard library"; cat "$(go env GOROOT)/LICENSE"; } > "$license"
go list -mod=readonly -deps -f '{{if .Module}}{{.Module.Dir}}{{end}}' "$pkg" | sort -u |
  while IFS= read -r dir; do
    if [ -n "$dir" ]; then
      printf '\n%s\n' "$(basename "$dir")"
      cat "$dir/LICENSE"
    fi
  done >> "$license"
