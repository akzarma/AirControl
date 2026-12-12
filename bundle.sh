#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
OUT="$1"
DEPS="$(cd "${AIR_MODULES:-node_modules}" && pwd)"
mkdir -p "$OUT"
cp Web/{index.html,style.css,app.webmanifest,icon-*.png} "$OUT/"
NODE_PATH="$DEPS" "$DEPS/.bin/esbuild" Web/main.js --bundle --minify --target=safari17 --outfile="$OUT/app.js"
{
  for pkg in curves hashes ciphers; do
    echo "@noble/$pkg"
    cat "$DEPS/@noble/$pkg/LICENSE"
    echo
  done
} >"$OUT/licenses.txt"
