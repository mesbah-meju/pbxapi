#!/usr/bin/env bash
# Restore application, public tree and optionally config from a protected backup.
set -euo pipefail

PKG_DIR="$(cd "$(dirname "$0")" && pwd)"
if [[ -f "${PKG_DIR}/install-lib.sh" ]]; then
  # shellcheck disable=SC1091
  source "${PKG_DIR}/install-lib.sh"
elif [[ -f /usr/local/share/automasapi/install-lib.sh ]]; then
  # shellcheck disable=SC1091
  source /usr/local/share/automasapi/install-lib.sh
fi

LOG_FILE="${LOG_ROOT}/rollback.log"
BACKUP=""
CONFIRM=0
RESTORE_CONFIG=0
RESTORE_HARDENING=0
HARDENING_PACKAGES=0
LIST=0

die() { echo "ERROR: $*" >&2; exit 1; }
log() { mkdir -p "$(dirname "$LOG_FILE")"; echo "[$(date -Is)] $*" >>"$LOG_FILE"; echo "$*"; }

usage() {
  cat <<'EOF'
Usage:
  bash rollback.sh --list
  bash rollback.sh --latest --confirm [--restore-config]
  bash rollback.sh --backup PATH --confirm [--restore-config]
  bash rollback.sh --restore-hardening [--hardening-packages] --confirm

  --restore-hardening    Restore files changed by the audit-remediation phase (headers, PHP
                         session ini, ModSecurity config, audit rules, Fail2ban jails, AMI ACLs,
                         template and jQuery edits). Combine with --backup/--latest or use alone.
  --hardening-packages   Also remove Automas-installed ModSecurity and undo advisory patches
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --list) LIST=1; shift ;;
    --backup) BACKUP="${2:-}"; shift 2 ;;
    --latest)
      if [[ -f "${STATE_DIR}/last_update_backup" ]]; then
        BACKUP="$(tr -d '[:space:]' <"${STATE_DIR}/last_update_backup")"
      elif [[ -f "${STATE_DIR}/last_upgrade_backup" ]]; then
        BACKUP="$(tr -d '[:space:]' <"${STATE_DIR}/last_upgrade_backup")"
      elif [[ -f "${STATE_DIR}/last_backup" ]]; then
        BACKUP="$(tr -d '[:space:]' <"${STATE_DIR}/last_backup")"
      else
        die "No recorded last backup"
      fi
      shift
      ;;
    --confirm) CONFIRM=1; shift ;;
    --restore-config) RESTORE_CONFIG=1; shift ;;
    --restore-hardening) RESTORE_HARDENING=1; shift ;;
    --hardening-packages) HARDENING_PACKAGES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1" ;;
  esac
done

[[ "$(id -u)" -eq 0 ]] || die "Run as root"
detect_runtime
if declare -F prepare_private_state >/dev/null; then prepare_private_state; fi
resolve_public_name ""

if [[ "$LIST" -eq 1 ]]; then
  echo "Backups under ${BACKUP_ROOT}:"
  if [[ -d "$BACKUP_ROOT" ]]; then
    find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort || ls -1 "$BACKUP_ROOT"
  else
    echo "(none)"
  fi
  exit 0
fi

if [[ "$RESTORE_HARDENING" -eq 1 && -z "$BACKUP" ]]; then
  declare -F hardening_rollback >/dev/null 2>&1 || die "install-hardening.sh is not available"
  if [[ "$CONFIRM" -ne 1 ]]; then
    echo "Plan: restore files changed by the audit-remediation phase$([[ "$HARDENING_PACKAGES" -eq 1 ]] && echo ', remove Automas-installed ModSecurity and undo advisory patches')"
    echo "Re-run with --confirm to apply."
    exit 0
  fi
  hardening_rollback "$HARDENING_PACKAGES"
  log "Audit-remediation rollback complete"
  exit 0
fi

[[ -n "$BACKUP" ]] || die "Specify --backup PATH or --latest"
[[ -d "$BACKUP" ]] || die "Backup directory not found: $BACKUP"

if [[ -f "${BACKUP}/backup.meta" ]]; then
  # shellcheck disable=SC1091
  source "${BACKUP}/backup.meta"
fi

html_archive=""
if [[ -f "${BACKUP}/html-public.tgz" ]]; then
  html_archive="${BACKUP}/html-public.tgz"
elif [[ -f "${BACKUP}/html-automasapi.tgz" ]]; then
  html_archive="${BACKUP}/html-automasapi.tgz"
  PUBLIC_ROOT="/var/www/html/automasapi"
fi

[[ -f "${BACKUP}/opt-automasapi.tgz" ]] || die "Missing opt-automasapi.tgz"
[[ -n "$html_archive" ]] || die "Missing public HTML backup"

if [[ "$CONFIRM" -ne 1 ]]; then
  echo "Plan: restore from ${BACKUP}"
  echo "  - ${APP_ROOT}"
  echo "  - ${PUBLIC_ROOT}"
  [[ "$RESTORE_CONFIG" -eq 1 ]] && echo "  - ${CONFIG_ROOT}"
  echo "Re-run with --confirm to apply."
  exit 0
fi

log "Rolling back from ${BACKUP}"
rm -rf "$APP_ROOT"
tar -C / -xzf "${BACKUP}/opt-automasapi.tgz"
rm -rf "$PUBLIC_ROOT"
tar -C / -xzf "$html_archive"

if [[ "$RESTORE_CONFIG" -eq 1 ]]; then
  [[ -f "${BACKUP}/etc-automasapi.tgz" ]] || die "Missing etc-automasapi.tgz"
  tar -C / -xzf "${BACKUP}/etc-automasapi.tgz"
fi

# If this backup captured the original Issabel API and the current public path is not /pbxapi,
# leave the restored original archive unused unless config restore requests it.
detect_runtime
resolve_public_name ""
# Re-apply current API access rules so trusted IPs and HTTPS survive rollback
# unless --restore-config restored an earlier configuration.
apply_api_access_rules
if declare -F theme_restore_managed_css >/dev/null 2>&1; then
  theme_restore_managed_css "$BACKUP"
fi
# Restored trees are scanned again. Confirmed malware is quarantined and never kept.
if declare -F scan_webshells >/dev/null 2>&1; then
  scan_webshells quarantine
fi
if declare -F apply_webroot_hardening >/dev/null 2>&1; then
  apply_webroot_hardening
fi
if [[ "$RESTORE_HARDENING" -eq 1 ]] && declare -F hardening_rollback >/dev/null 2>&1; then
  hardening_rollback "$HARDENING_PACKAGES"
fi
log "Rollback complete"
echo "Restored from ${BACKUP}"
