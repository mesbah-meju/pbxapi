#!/usr/bin/env bash
# Automas API rollback — restore application and public trees from a protected backup.
# Does not re-enable legacy API HTTP access. Config restore is explicit.
set -euo pipefail

STATE_DIR="/var/lib/automasapi/install-state"
BACKUP_ROOT="/var/lib/automasapi/backups"
APP_ROOT="/opt/automasapi"
PUBLIC_ROOT="/var/www/html/automasapi"
CONFIG_ROOT="/etc/automasapi"
LOG_FILE="/var/log/automasapi/rollback.log"
LEGACY_DENY_CONF="/etc/httpd/conf.d/automasapi-legacy-pbxapi-deny.conf"

BACKUP=""
CONFIRM=0
RESTORE_CONFIG=0
LIST=0

die() { echo "ERROR: $*" >&2; exit 1; }
log() { mkdir -p "$(dirname "$LOG_FILE")"; echo "[$(date -Is)] $*" | tee -a "$LOG_FILE"; }

usage() {
  cat <<'EOF'
Usage:
  bash rollback.sh --list
  bash rollback.sh --backup /var/lib/automasapi/backups/update-YYYYMMDDHHMMSS --confirm
  bash rollback.sh --latest --confirm [--restore-config]

Options:
  --list              List available backups
  --backup PATH       Backup directory to restore
  --latest            Use last_update_backup / last_upgrade_backup
  --confirm           Required to apply restore
  --restore-config    Also restore /etc/automasapi from backup (dangerous)
  -h, --help          Show help

Restores /opt/automasapi and /var/www/html/automasapi by default.
Does not start/stop services beyond Apache reload after restore.
Does not re-enable legacy /pbxapi HTTP access.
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
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1" ;;
  esac
done

[[ "$(id -u)" -eq 0 ]] || die "Run as root"

if [[ "$LIST" -eq 1 ]]; then
  echo "Backups under ${BACKUP_ROOT}:"
  if [[ -d "$BACKUP_ROOT" ]]; then
    find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null \
      | sort || ls -1 "$BACKUP_ROOT"
  else
    echo "(none)"
  fi
  exit 0
fi

[[ -n "$BACKUP" ]] || die "Specify --backup PATH or --latest (see --help)"
[[ -d "$BACKUP" ]] || die "Backup directory not found: $BACKUP"
[[ -f "${BACKUP}/opt-automasapi.tgz" ]] || die "Missing ${BACKUP}/opt-automasapi.tgz"
[[ -f "${BACKUP}/html-automasapi.tgz" ]] || die "Missing ${BACKUP}/html-automasapi.tgz"

if [[ "$CONFIRM" -ne 1 ]]; then
  echo "Plan: restore app from ${BACKUP}"
  echo "  - ${APP_ROOT} from opt-automasapi.tgz"
  echo "  - ${PUBLIC_ROOT} from html-automasapi.tgz"
  [[ "$RESTORE_CONFIG" -eq 1 ]] && echo "  - ${CONFIG_ROOT} from etc-automasapi.tgz"
  echo "Re-run with --confirm to apply."
  exit 0
fi

log "Rolling back from ${BACKUP}"
mkdir -p "$(dirname "$APP_ROOT")" "$(dirname "$PUBLIC_ROOT")"

rm -rf "$APP_ROOT"
tar -C / -xzf "${BACKUP}/opt-automasapi.tgz"
log "Restored ${APP_ROOT}"

rm -rf "$PUBLIC_ROOT"
tar -C / -xzf "${BACKUP}/html-automasapi.tgz"
log "Restored ${PUBLIC_ROOT}"

if [[ "$RESTORE_CONFIG" -eq 1 ]]; then
  [[ -f "${BACKUP}/etc-automasapi.tgz" ]] || die "Missing etc-automasapi.tgz for --restore-config"
  tar -C / -xzf "${BACKUP}/etc-automasapi.tgz"
  log "Restored ${CONFIG_ROOT}"
fi

# Keep legacy deny in place
if [[ -d /var/www/html/pbxapi && ! -f "$LEGACY_DENY_CONF" ]]; then
  cat >"$LEGACY_DENY_CONF" <<'EOF'
# Managed by Automas API — denies public access to the legacy API path.
<Directory "/var/www/html/pbxapi">
    Require all denied
</Directory>
EOF
  log "Re-asserted legacy HTTP deny"
fi

if command -v apachectl >/dev/null; then
  apachectl configtest || die "Apache configtest failed after rollback"
fi
systemctl reload httpd 2>/dev/null || systemctl reload apache2 2>/dev/null || true

log "Automas API rollback complete"
echo "Restored from ${BACKUP}"
