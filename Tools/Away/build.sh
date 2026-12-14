#!/bin/bash
set -euo pipefail
exec bash "$(dirname "$0")/../build-helper.sh" Away Tailscale "$@"
