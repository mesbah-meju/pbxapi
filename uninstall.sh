#!/usr/bin/env bash
# Uninstall Automas API. Restores the original Issabel PBX API when a backup exists.
set -euo pipefail

PKG_DIR="$(cd "$(dirname "$0")" && pwd)"
if [[ -f "${PKG_DIR}/install-lib.sh" ]]; then
  # shellcheck disable=SC1091
  source "${PKG_DIR}/install-lib.sh"
else
  # shellcheck disable=SC1091
  source /usr/local/share/automasapi/install-lib.sh
fi

UNINSTALL_APPROVAL="${STATE_DIR}/uninstall.approved"
LOG_FILE="${LOG_ROOT}/uninstall.log"
die() { echo "ERROR: $*" >&2; exit 1; }
log() { mkdir -p "$(dirname "$LOG_FILE")"; echo "[$(date -Is)] $*" >>"$LOG_FILE"; echo "$*"; }

[[ "$(id -u)" -eq 0 ]] || die "Run as root"
[[ -f "$UNINSTALL_APPROVAL" ]] || die "Refusing uninstall without ${UNINSTALL_APPROVAL}"

detect_runtime
prepare_private_state
resolve_public_name ""

stamp="$(date +%Y%m%d%H%M%S)"
dest="${BACKUP_ROOT}/uninstall-${stamp}"
log "Backup before uninstall: ${dest}"
write_backup "$dest"
prune_backups

if declare -F theme_restore >/dev/null 2>&1 && [[ -f "${STATE_DIR}/theme.managed" ]]; then
  theme_restore
fi

rm -rf "$PUBLIC_ROOT"
rm -rf "$APP_ROOT"
rm -f "$APACHE_CONF" "$CTL_PATH"
remove_security_hardening

# Restore original Issabel API when this install replaced /var/www/html/pbxapi.
if [[ "$PUBLIC_NAME" == "pbxapi" ]]; then
  latest_legacy=""
  if [[ -f "${ORIGINAL_LEGACY_BACKUP}/pbxapi.tgz" ]]; then
    latest_legacy="$ORIGINAL_LEGACY_BACKUP"
  elif [[ -f "${STATE_DIR}/original_issabel_backup" ]]; then
    latest_legacy="$(tr -d '[:space:]' <"${STATE_DIR}/original_issabel_backup")"
  elif [[ -f "${STATE_DIR}/last_backup" ]]; then
    latest_legacy="$(tr -d '[:space:]' <"${STATE_DIR}/last_backup")"
  fi
  if [[ -n "$latest_legacy" && -f "${latest_legacy}/pbxapi.tgz" ]]; then
    tar -C / -xzf "${latest_legacy}/pbxapi.tgz"
    log "Restored original Issabel PBX API from ${latest_legacy}"
  fi
fi

if [[ "${AUTOMASAPI_PURGE_CONFIG:-0}" == "1" ]]; then
  rm -rf "$CONFIG_ROOT"
fi

apache_reload || true
log "Uninstalled. Backup at ${dest}"
