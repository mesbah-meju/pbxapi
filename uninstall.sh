#!/usr/bin/env bash
# Automas API uninstall — backs up and removes application and public entry points.
# Does not re-enable HTTP access to the legacy API path.
set -euo pipefail

STATE_DIR="/var/lib/automasapi/install-state"
BACKUP_ROOT="/var/lib/automasapi/backups"
APP_ROOT="/opt/automasapi"
PUBLIC_ROOT="/var/www/html/automasapi"
CONFIG_ROOT="/etc/automasapi"
APACHE_CONF="/etc/httpd/conf.d/automasapi.conf"
LEGACY_DENY_CONF="/etc/httpd/conf.d/automasapi-legacy-pbxapi-deny.conf"
UNINSTALL_APPROVAL="${STATE_DIR}/uninstall.approved"
LOG_FILE="/var/log/automasapi/uninstall.log"

die() { echo "ERROR: $*" >&2; exit 1; }
log() { mkdir -p "$(dirname "$LOG_FILE")"; echo "[$(date -Is)] $*" | tee -a "$LOG_FILE"; }

[[ "$(id -u)" -eq 0 ]] || die "Run as root"
[[ -f "$UNINSTALL_APPROVAL" ]] || die "Refusing uninstall without ${UNINSTALL_APPROVAL}"

stamp="$(date +%Y%m%d%H%M%S)"
dest="${BACKUP_ROOT}/uninstall-${stamp}"
mkdir -p "$dest"
log "Backup before uninstall: ${dest}"
[[ -d "$APP_ROOT" ]] && tar -C / -czf "${dest}/opt-automasapi.tgz" opt/automasapi || true
[[ -d "$PUBLIC_ROOT" ]] && tar -C / -czf "${dest}/html-automasapi.tgz" var/www/html/automasapi || true
[[ -d "$CONFIG_ROOT" ]] && tar -C / -czf "${dest}/etc-automasapi.tgz" etc/automasapi || true
chmod -R go-rwx "$dest"

rm -rf "$PUBLIC_ROOT"
rm -rf "$APP_ROOT"
rm -f "$APACHE_CONF"

# Keep legacy deny in place by default so a restored legacy package stays blocked.
if [[ "${AUTOMASAPI_DROP_LEGACY_DENY:-0}" == "1" ]]; then
  log "Removing legacy deny conf (AUTOMASAPI_DROP_LEGACY_DENY=1)"
  rm -f "$LEGACY_DENY_CONF"
else
  log "Keeping ${LEGACY_DENY_CONF} to prevent accidental legacy exposure"
fi

# Preserve /etc/automasapi and runtime logs/backups unless forced.
if [[ "${AUTOMASAPI_PURGE_CONFIG:-0}" == "1" ]]; then
  rm -rf "$CONFIG_ROOT"
fi

if command -v apachectl >/dev/null; then
  apachectl configtest || true
fi
systemctl reload httpd 2>/dev/null || systemctl reload apache2 2>/dev/null || true

log "Automas API uninstalled. Backup at ${dest}"
echo "Note: legacy API HTTP access was not re-enabled."
