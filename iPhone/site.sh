#!/bin/bash
# Build the same signed, offline controller UI into the iPhone application.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
if ! command -v node >/dev/null && [ -d "$HOME/.nvm/versions/node" ]; then
  export PATH="$(ls -d "$HOME"/.nvm/versions/node/*/bin | sort -V | tail -1):$PATH"
fi
OUT="$1"
DEPS="${AIR_MODULES:-node_modules}"
mkdir -p "$OUT"
cp Web/{index.html,icon-180.png,app.webmanifest} "$OUT/"
sed -i '' -e 's@href="/@href="@g' -e 's@src="/@src="@g' -e 's/AIRCONTROL_VERSION/0.13.18/' "$OUT/index.html"
"$DEPS/.bin/esbuild" Web/style.css --minify --target=safari17 --outfile="$OUT/style.css"
NODE_PATH="$DEPS" "$DEPS/.bin/esbuild" Web/main.js --format=esm --bundle --minify --target=safari17 --outfile="$OUT/app.js"
{
  for pkg in curves hashes ciphers; do cat "$DEPS/@noble/$pkg/LICENSE"; done
  cat "$DEPS/@novnc/novnc/LICENSE.txt" "$DEPS/@novnc/novnc/AUTHORS" "$DEPS/@novnc/novnc/docs"/LICENSE.* "$DEPS/@novnc/novnc/vendor/pako/LICENSE"
} >"$OUT/licenses.txt"
