#!/usr/bin/env bash
# Automas API update — preserves configuration, credentials, AMI, IP allowlists,
# CDR repair settings, and API database permissions. Redeploys application code
# and provisions the dedicated CDR maintenance account when secrets are missing.
set -euo pipefail

PKG_DIR="$(cd "$(dirname "$0")" && pwd)"
STATE_DIR="/var/lib/automasapi/install-state"
BACKUP_ROOT="/var/lib/automasapi/backups"
APP_ROOT="/opt/automasapi"
PUBLIC_ROOT="/var/www/html/automasapi"
CONFIG_ROOT="/etc/automasapi"
LOG_FILE="/var/log/automasapi/update.log"
LEGACY_DENY_CONF="/etc/httpd/conf.d/automasapi-legacy-pbxapi-deny.conf"
APPROVAL_FILE="${STATE_DIR}/activation.approved"

die() { echo "ERROR: $*" >&2; exit 1; }
log() { mkdir -p "$(dirname "$LOG_FILE")"; echo "[$(date -Is)] $*" | tee -a "$LOG_FILE"; }

[[ "$(id -u)" -eq 0 ]] || die "Run as root"
[[ -f "${PKG_DIR}/install.sh" ]] || die "install.sh missing"
[[ -d "$APP_ROOT" ]] || die "Automas API not installed; run bash install.sh first"
[[ -f "${CONFIG_ROOT}/automasapi.conf" ]] || die "Missing config ${CONFIG_ROOT}/automasapi.conf — refuse to update without preserving config"

# Snapshot existing config keys that must survive (informational; file itself is never overwritten).
preserve_note() {
  log "Preserving ${CONFIG_ROOT}/automasapi.conf (credentials, JWT, IP allowlist, CDR repair)"
  log "Preserving Issabel AMI credentials from /etc/issabel.conf"
  log "Preserving existing API database grants and AMI permissions"
  log "Ensuring the dedicated CDR maintenance account, grants and approval secret"
}

stamp="$(date +%Y%m%d%H%M%S)"
dest="${BACKUP_ROOT}/update-${stamp}"
mkdir -p "$dest" "$STATE_DIR"
preserve_note
log "Backing up current deployment to ${dest}"
tar -C / -czf "${dest}/opt-automasapi.tgz" opt/automasapi
tar -C / -czf "${dest}/html-automasapi.tgz" var/www/html/automasapi
tar -C / -czf "${dest}/etc-automasapi.tgz" etc/automasapi
chmod -R go-rwx "$dest"
echo "$dest" >"${STATE_DIR}/last_update_backup"
echo "$dest" >"${STATE_DIR}/last_upgrade_backup"
ln -sfn "$dest" "${STATE_DIR}/last_backup_link" 2>/dev/null || true

# Preserve config; redeploy code/public via installer steps without clobbering conf.
# install.sh deploy_files only creates automasapi.conf when absent.
# Missing CDR keys are appended later; existing values are never overwritten.
rm -f "${STATE_DIR}/steps/deploy" "${STATE_DIR}/steps/perms" \
      "${STATE_DIR}/steps/validate" "${STATE_DIR}/steps/apache" \
      "${STATE_DIR}/steps/legacy_http"

# Skip API DB grant chatter on updates unless explicitly requested.
# CDR maintenance provisioning still runs and preserves existing secrets.
export AUTOMASAPI_SKIP_DB="${AUTOMASAPI_SKIP_DB:-1}"

log "Running install.sh for update deploy (config preserved)"
"${PKG_DIR}/install.sh"

# Install / refresh management CLI
if [[ -f "${PKG_DIR}/bin/automasapi-ctl" ]]; then
  install -m 0755 "${PKG_DIR}/bin/automasapi-ctl" /usr/local/sbin/automasapi-ctl
  log "Installed /usr/local/sbin/automasapi-ctl"
fi

# Re-assert legacy deny if a package manager restored the legacy API path.
if [[ -d /var/www/html/pbxapi ]]; then
  log "Legacy API path present after update — ensuring HTTP deny"
  cat >"$LEGACY_DENY_CONF" <<'EOF'
# Managed by Automas API — denies public access to the legacy API path.
<Directory "/var/www/html/pbxapi">
    Require all denied
</Directory>
EOF
fi

if [[ -f "$APPROVAL_FILE" ]]; then
  log "Re-activating Automas API after update (prior activation approval present)"
  "${PKG_DIR}/install.sh" --activate
else
  log "Update files deployed. Activation approval is still required before production use."
fi

log "Automas API update complete"
echo "Backup: ${dest}"
echo "Rollback: sudo bash ${PKG_DIR}/rollback.sh --backup ${dest} --confirm"
echo "Or: sudo automasapi-ctl rollback"
