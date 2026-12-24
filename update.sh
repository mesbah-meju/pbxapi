#!/usr/bin/env bash
# Automas API update — preserves public URL, credentials and configuration.
set -euo pipefail

PKG_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "${PKG_DIR}/install-lib.sh"

LOG_FILE="${LOG_ROOT}/update.log"
die() { echo "ERROR: $*" >&2; exit 1; }
log() { mkdir -p "$(dirname "$LOG_FILE")"; echo "[$(date -Is)] $*" >>"$LOG_FILE"; echo "$*"; }

[[ "$(id -u)" -eq 0 ]] || die "Run as root"
if declare -F secure_package_source >/dev/null 2>&1; then
  secure_package_source "$PKG_DIR"
fi
[[ -f "${PKG_DIR}/install.sh" ]] || die "install.sh missing"
[[ -d "$APP_ROOT" ]] || die "Not installed; run bash install.sh first"
[[ -f "${CONFIG_ROOT}/automasapi.conf" ]] || die "Missing config — refuse to update"

detect_os
detect_runtime
prepare_private_state
resolve_public_name ""
verify_package_integrity "$PKG_DIR"

stamp="$(date +%Y%m%d%H%M%S)"
dest="${BACKUP_ROOT}/update-${stamp}"
mkdir -p "$dest" "$STATE_DIR"
log "Preserving ${PUBLIC_URL_PATH}, credentials, JWT, AMI and allowlists"
preserve_original_legacy_backup
write_backup "$dest"
echo "$dest" >"${STATE_DIR}/last_update_backup"
echo "$dest" >"${STATE_DIR}/last_upgrade_backup"
prune_backups

# Force redeploy of code while preserving config and public URL.
rm -f "${STATE_DIR}/steps/deploy" "${STATE_DIR}/steps/perms"

log "Updating from ${PKG_DIR}"
bash "${PKG_DIR}/install.sh" "$@"

prune_backups
log "Update complete"
echo "Backup: ${dest}"
echo "Rollback: sudo bash ${PKG_DIR}/rollback.sh --backup ${dest} --confirm"
