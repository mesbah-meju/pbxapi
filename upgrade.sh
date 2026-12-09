#!/usr/bin/env bash
# Compatibility wrapper — prefer update.sh for existing installations.
set -euo pipefail
PKG_DIR="$(cd "$(dirname "$0")" && pwd)"
exec bash "${PKG_DIR}/update.sh" "$@"
