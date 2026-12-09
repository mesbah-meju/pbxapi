#!/usr/bin/env bash
# Automas API installer — idempotent, upgrade-safe, resume-safe.
# Does not run automatically; execute manually on the PBX host as root.
set -euo pipefail

PKG_DIR="$(cd "$(dirname "$0")" && pwd)"
MANIFEST="${PKG_DIR}/manifest.json"
VERSION="$(tr -d '[:space:]' < "${PKG_DIR}/VERSION")"
STATE_DIR="/var/lib/automasapi/install-state"
LOCK_FILE="${STATE_DIR}/install.lock"
LOG_FILE="/var/log/automasapi/install.log"
APPROVAL_FILE="${STATE_DIR}/activation.approved"
REMOVAL_APPROVAL="${STATE_DIR}/legacy-removal.approved"

APP_ROOT="/opt/automasapi"
PUBLIC_ROOT="/var/www/html/automasapi"
CONFIG_ROOT="/etc/automasapi"
RUNTIME_ROOT="/var/lib/automasapi"
LOG_ROOT="/var/log/automasapi"
BACKUP_ROOT="/var/lib/automasapi/backups"
LEGACY_API="/var/www/html/pbxapi"
APACHE_CONF="/etc/httpd/conf.d/automasapi.conf"
LEGACY_DENY_CONF="/etc/httpd/conf.d/automasapi-legacy-pbxapi-deny.conf"

die() { echo "ERROR: $*" >&2; exit 1; }
log() {
  mkdir -p "$(dirname "$LOG_FILE")"
  echo "[$(date -Is)] $*" | tee -a "$LOG_FILE"
}

need_root() {
  [[ "$(id -u)" -eq 0 ]] || die "Run as root"
}

detect_web_user() {
  if id apache >/dev/null 2>&1; then echo apache; return; fi
  if id www-data >/dev/null 2>&1; then echo www-data; return; fi
  if id nginx >/dev/null 2>&1; then echo nginx; return; fi
  echo apache
}

detect_web_group() {
  local u="$1"
  id -gn "$u" 2>/dev/null || echo "$u"
}

acquire_lock() {
  mkdir -p "$STATE_DIR"
  if [[ -f "$LOCK_FILE" ]]; then
    local oldpid
    oldpid="$(cat "$LOCK_FILE" 2>/dev/null || true)"
    if [[ -n "${oldpid}" ]] && kill -0 "$oldpid" 2>/dev/null; then
      die "Another install is running (pid ${oldpid})"
    fi
    log "Removing stale lock from pid ${oldpid:-unknown}"
  fi
  echo $$ >"$LOCK_FILE"
  trap 'rm -f "$LOCK_FILE"' EXIT
}

mark_step() {
  mkdir -p "$STATE_DIR/steps"
  touch "$STATE_DIR/steps/$1"
}

step_done() {
  [[ -f "$STATE_DIR/steps/$1" ]]
}

validate_prereqs() {
  log "Validating prerequisites"
  command -v php >/dev/null || die "php missing"
  command -v httpd >/dev/null || command -v apache2 >/dev/null || die "Apache missing"
  command -v mysql >/dev/null || die "mysql client missing"
  command -v sox >/dev/null || log "WARNING: sox not found (recording/MOH conversion will fail)"
  php -r 'exit(version_compare(PHP_VERSION, "7.4.0", ">=") ? 0 : 1);' \
    || die "PHP 7.4+ required"
  [[ -f /etc/issabel.conf ]] || die "/etc/issabel.conf not found (Issabel required)"
  [[ -f "$MANIFEST" ]] || die "manifest.json missing"
  [[ -f "${PKG_DIR}/bootstrap.php" ]] || die "bootstrap.php missing"
  mark_step prereqs
}

create_dirs() {
  step_done dirs && return 0
  local web_user web_group
  web_user="$(detect_web_user)"
  web_group="$(detect_web_group "$web_user")"
  log "Creating directories (web user=${web_user})"
  mkdir -p "$APP_ROOT" "$PUBLIC_ROOT" "$CONFIG_ROOT" "$RUNTIME_ROOT/ratelimit" \
           "$LOG_ROOT" "$BACKUP_ROOT" "$STATE_DIR"
  chown root:"$web_group" "$APP_ROOT" "$PUBLIC_ROOT" "$CONFIG_ROOT"
  chown "$web_user:$web_group" "$RUNTIME_ROOT" "$RUNTIME_ROOT/ratelimit" "$LOG_ROOT"
  chmod 0755 "$APP_ROOT" "$PUBLIC_ROOT"
  chmod 0750 "$CONFIG_ROOT" "$RUNTIME_ROOT" "$LOG_ROOT"
  chmod 0700 "$BACKUP_ROOT"
  mark_step dirs
}

backup_legacy_and_existing() {
  step_done backup && return 0
  local stamp dest
  stamp="$(date +%Y%m%d%H%M%S)"
  dest="${BACKUP_ROOT}/preinstall-${stamp}"
  mkdir -p "$dest"
  log "Writing protected backup to ${dest}"
  [[ -d "$LEGACY_API" ]] && tar -C / -czf "${dest}/pbxapi.tgz" var/www/html/pbxapi || true
  [[ -d "$APP_ROOT" ]] && tar -C / -czf "${dest}/opt-automasapi.tgz" opt/automasapi || true
  [[ -d "$PUBLIC_ROOT" ]] && tar -C / -czf "${dest}/html-automasapi.tgz" var/www/html/automasapi || true
  [[ -d "$CONFIG_ROOT" ]] && tar -C / -czf "${dest}/etc-automasapi.tgz" etc/automasapi || true
  chmod -R go-rwx "$dest"
  echo "$dest" >"${STATE_DIR}/last_backup"
  mark_step backup
}

copy_tree() {
  local src="$1" dst="$2"
  mkdir -p "$dst"
  if [[ -d "$src" ]]; then
    cp -a "$src"/. "$dst"/
  else
    mkdir -p "$(dirname "$dst")"
    cp -a "$src" "$dst"
  fi
}

deploy_files() {
  step_done deploy && return 0
  log "Deploying application and public entry"
  copy_tree "${PKG_DIR}/bootstrap.php" "${APP_ROOT}/bootstrap.php"
  copy_tree "${PKG_DIR}/lib" "${APP_ROOT}/lib"
  copy_tree "${PKG_DIR}/models" "${APP_ROOT}/models"
  copy_tree "${PKG_DIR}/controllers" "${APP_ROOT}/controllers"
  [[ -f "${PKG_DIR}/Parsedown.php" ]] && cp -a "${PKG_DIR}/Parsedown.php" "${APP_ROOT}/Parsedown.php"
  cp -a "${PKG_DIR}/VERSION" "${APP_ROOT}/VERSION"
  cp -a "${PKG_DIR}/manifest.json" "${APP_ROOT}/manifest.json"

  mkdir -p "${PUBLIC_ROOT}/assets"
  cp -a "${PKG_DIR}/public/index.php" "${PUBLIC_ROOT}/index.php"
  cp -a "${PKG_DIR}/public/index.html" "${PUBLIC_ROOT}/index.html"
  cp -a "${PKG_DIR}/public/.htaccess" "${PUBLIC_ROOT}/.htaccess"
  cp -a "${PKG_DIR}/public/assets/." "${PUBLIC_ROOT}/assets/"

  # Management helpers (never overwrite live automasapi.conf)
  mkdir -p /usr/local/share/automasapi
  for helper in update.sh upgrade.sh uninstall.sh rollback.sh verify-release.sh; do
    [[ -f "${PKG_DIR}/${helper}" ]] && cp -a "${PKG_DIR}/${helper}" "/usr/local/share/automasapi/${helper}"
  done
  if [[ -f "${PKG_DIR}/bin/automasapi-ctl" ]]; then
    install -m 0755 "${PKG_DIR}/bin/automasapi-ctl" /usr/local/sbin/automasapi-ctl
    cp -a "${PKG_DIR}/bin/automasapi-ctl" "${APP_ROOT}/automasapi-ctl"
  fi
  [[ -f "${PKG_DIR}/rollback.sh" ]] && cp -a "${PKG_DIR}/rollback.sh" "${APP_ROOT}/rollback.sh"

  if [[ ! -f "${CONFIG_ROOT}/automasapi.conf" ]]; then
    cp -a "${PKG_DIR}/config/automasapi.conf.example" "${CONFIG_ROOT}/automasapi.conf"
    log "Created ${CONFIG_ROOT}/automasapi.conf — edit credentials before activation"
  else
    log "Preserving existing ${CONFIG_ROOT}/automasapi.conf"
  fi
  cp -a "${PKG_DIR}/config/apache-automasapi.conf.example" "${CONFIG_ROOT}/apache-automasapi.conf.example"

  mark_step deploy
}

apply_permissions() {
  local web_user web_group
  web_user="$(detect_web_user)"
  web_group="$(detect_web_group "$web_user")"
  log "Applying ownership and hardening permissions"
  chown -R root:"$web_group" "$APP_ROOT"
  find "$APP_ROOT" -type d -exec chmod 0755 {} \;
  find "$APP_ROOT" -type f -exec chmod 0640 {} \;
  # PHP execution user must not write application source.
  chmod -R u-w,g-w "$APP_ROOT" || true
  # Restore root write for future upgrades by root only.
  chown -R root:"$web_group" "$APP_ROOT"
  find "$APP_ROOT" -type d -exec chmod 0755 {} \;
  find "$APP_ROOT" -type f -exec chmod 0640 {} \;

  chown -R root:"$web_group" "$PUBLIC_ROOT"
  find "$PUBLIC_ROOT" -type d -exec chmod 0755 {} \;
  find "$PUBLIC_ROOT" -type f -exec chmod 0644 {} \;

  chown -R root:"$web_group" "$CONFIG_ROOT"
  chmod 0750 "$CONFIG_ROOT"
  find "$CONFIG_ROOT" -type f -exec chmod 0640 {} \;

  chown -R "$web_user:$web_group" "$RUNTIME_ROOT/ratelimit" "$LOG_ROOT"
  chmod 0750 "$RUNTIME_ROOT/ratelimit" "$LOG_ROOT"

  # Deny PHP execution semantics in writable runtime via .htaccess where applicable.
  printf '%s\n' '<FilesMatch "\.php$">' '  Require all denied' '</FilesMatch>' \
    >"${RUNTIME_ROOT}/.htaccess" || true
  mark_step perms
}

configure_database() {
  step_done database && return 0
  log "Database provisioning helper"
  if [[ "${AUTOMASAPI_SKIP_DB:-0}" == "1" ]]; then
    log "Skipping DB provisioning (AUTOMASAPI_SKIP_DB=1)"
    mark_step database
    return 0
  fi
  if [[ ! -f "${CONFIG_ROOT}/automasapi.conf" ]]; then
    die "Missing ${CONFIG_ROOT}/automasapi.conf"
  fi
  # shellcheck disable=SC1090
  local db_user db_pass
  db_user="$(awk -F= '/^automasapi_db_user=/{print $2}' "${CONFIG_ROOT}/automasapi.conf" | tail -n1)"
  db_pass="$(awk -F= '/^automasapi_db_pass=/{print $2}' "${CONFIG_ROOT}/automasapi.conf" | tail -n1)"
  if [[ -z "$db_user" || "$db_pass" == CHANGE_ME* || -z "$db_pass" ]]; then
    log "WARNING: Set automasapi_db_user/pass in ${CONFIG_ROOT}/automasapi.conf then re-run"
    log "Example grants (run as MySQL admin):"
    cat <<EOF
CREATE USER IF NOT EXISTS '${db_user:-automasapi}'@'localhost' IDENTIFIED BY '***';
GRANT SELECT,INSERT,UPDATE,DELETE,CREATE,INDEX ON asterisk.* TO '${db_user:-automasapi}'@'localhost';
GRANT SELECT,INSERT,UPDATE,DELETE,CREATE,INDEX ON asteriskcdrdb.* TO '${db_user:-automasapi}'@'localhost';
-- CDR repair maintenance account (ALTER only on cdr):
-- CREATE USER IF NOT EXISTS 'automasapi_maint'@'localhost' IDENTIFIED BY '***';
-- GRANT ALTER ON asteriskcdrdb.cdr TO 'automasapi_maint'@'localhost';
FLUSH PRIVILEGES;
EOF
  elif [[ "${AUTOMASAPI_APPLY_DB:-0}" == "1" ]]; then
    local rootpw
    rootpw="$(awk -F= '/^mysqlrootpwd=/{print $2}' /etc/issabel.conf | tail -n1)"
    mysql -uroot -p"${rootpw}" <<SQL
CREATE USER IF NOT EXISTS '${db_user}'@'localhost' IDENTIFIED BY '${db_pass}';
GRANT SELECT,INSERT,UPDATE,DELETE,CREATE,INDEX ON asterisk.* TO '${db_user}'@'localhost';
GRANT SELECT,INSERT,UPDATE,DELETE,CREATE,INDEX ON asteriskcdrdb.* TO '${db_user}'@'localhost';
FLUSH PRIVILEGES;
SQL
    log "Database user privileges applied"
  else
    log "DB credentials present. Set AUTOMASAPI_APPLY_DB=1 to apply grants automatically."
  fi
  mark_step database
}

install_apache_conf() {
  step_done apache && return 0
  log "Installing Apache configuration"
  if [[ -d /etc/httpd/conf.d ]]; then
    cp -a "${PKG_DIR}/config/apache-automasapi.conf.example" "$APACHE_CONF"
  elif [[ -d /etc/apache2/conf-available ]]; then
    cp -a "${PKG_DIR}/config/apache-automasapi.conf.example" /etc/apache2/conf-available/automasapi.conf
    a2enconf automasapi || true
  else
    die "Unsupported Apache layout"
  fi
  if command -v apachectl >/dev/null; then
    apachectl configtest || die "Apache configtest failed"
  fi
  mark_step apache
}

disable_legacy_http() {
  step_done legacy_http && return 0
  if [[ ! -d "$LEGACY_API" ]]; then
    log "No legacy ${LEGACY_API} detected"
    mark_step legacy_http
    return 0
  fi
  log "Disabling HTTP access to legacy API path (directory retained until explicit removal)"
  cat >"$LEGACY_DENY_CONF" <<'EOF'
# Managed by Automas API — denies public access to the legacy API path.
<Directory "/var/www/html/pbxapi">
    Require all denied
</Directory>
EOF
  # Optional deny marker inside the legacy tree when writable.
  if [[ -w "$LEGACY_API" ]]; then
    printf '%s\n' 'Require all denied' 'Deny from all' >"${LEGACY_API}/.htaccess.automas-disabled" || true
  fi
  mark_step legacy_http
}

validate_replacement() {
  step_done validate && return 0
  log "Validating deployment"
  [[ -f "${APP_ROOT}/bootstrap.php" ]] || die "bootstrap missing"
  [[ -f "${PUBLIC_ROOT}/index.php" ]] || die "public index missing"
  [[ -f "${PUBLIC_ROOT}/index.html" ]] || die "landing page missing"
  [[ -f "${CONFIG_ROOT}/automasapi.conf" ]] || die "config missing"
  php -l "${APP_ROOT}/bootstrap.php" >/dev/null
  php -l "${PUBLIC_ROOT}/index.php" >/dev/null
  if [[ -f "${PKG_DIR}/checksums.sha256" ]] \
      && grep -Eq '^[0-9a-fA-F]{64}[[:space:]]' "${PKG_DIR}/checksums.sha256"; then
    log "Verifying package checksums"
    (cd "$PKG_DIR" && sha256sum -c checksums.sha256) || die "Checksum verification failed"
  else
    log "Recording post-install inventory checksums"
    (cd "$APP_ROOT" && find . -type f -print0 | sort -z | xargs -0 sha256sum) \
      >"${STATE_DIR}/installed.sha256" || true
  fi
  mark_step validate
}

reload_apache() {
  if command -v systemctl >/dev/null; then
    systemctl reload httpd 2>/dev/null || systemctl reload apache2 2>/dev/null || true
  fi
}

print_activation_gate() {
  cat <<EOF

========================================================================
Automas API ${VERSION} — Automas Technologies

Files are deployed. Activation is gated.

Before serving production traffic:

  1) Edit ${CONFIG_ROOT}/automasapi.conf
     - Set automasapi_db_user / automasapi_db_pass (dedicated DB user)
     - Set automasapi_jwt_secret (Base64, >=32 random bytes)
     - Set automasapi_allowed_ips to trusted backends
     - AMI uses existing Issabel admin + amiadminpwd (no new AMI user)
  2) Ensure the JWT secret is unique and not a placeholder
  3) Approve activation:
       touch ${APPROVAL_FILE}
       ${PKG_DIR}/install.sh --activate

If a legacy API directory is present, HTTP access is denied until:

       touch ${REMOVAL_APPROVAL}
       ${PKG_DIR}/install.sh --remove-legacy

========================================================================
EOF
}

activate() {
  [[ -f "$APPROVAL_FILE" ]] || die "Missing ${APPROVAL_FILE} — refuse to activate"
  # Fail closed if placeholders remain
  grep -q 'CHANGE_ME' "${CONFIG_ROOT}/automasapi.conf" \
    && die "Replace CHANGE_ME placeholders in ${CONFIG_ROOT}/automasapi.conf"
  grep -q 'automasapi_jwt_secret=CHANGE_ME' "${CONFIG_ROOT}/automasapi.conf" \
    && die "JWT secret still placeholder"
  validate_replacement
  if command -v apachectl >/dev/null; then
    apachectl configtest || die "Apache configtest failed"
  fi
  reload_apache
  mark_step activated
  log "Automas API activated"
  echo "Active at https://<PBX_DOMAIN>/automasapi"
}

remove_legacy() {
  [[ -f "$REMOVAL_APPROVAL" ]] || die "Missing ${REMOVAL_APPROVAL}"
  [[ -f "${STATE_DIR}/steps/activated" ]] || die "Activate Automas API before removing legacy"
  [[ -d "$LEGACY_API" ]] || { log "Legacy path absent"; return 0; }
  local stamp dest
  stamp="$(date +%Y%m%d%H%M%S)"
  dest="${BACKUP_ROOT}/legacy-removal-${stamp}"
  mkdir -p "$dest"
  tar -C / -czf "${dest}/pbxapi.tgz" var/www/html/pbxapi
  chmod -R go-rwx "$dest"
  rm -rf "$LEGACY_API"
  log "Legacy API path removed after backup ${dest}"
  # Keep deny conf in place if package managers restore the legacy path.
  [[ -f "$LEGACY_DENY_CONF" ]] || disable_legacy_http
  mark_step legacy_removed
}

usage() {
  cat <<EOF
Usage: $0 [--activate|--remove-legacy|--help]

Default mode deploys files, backs up legacy API, denies legacy HTTP,
and waits for explicit activation approval.

Existing installations: use bash update.sh (preserves config).
Management: automasapi-ctl version|status|health|update|rollback

Environment:
  AUTOMASAPI_SKIP_DB=1      Skip DB messaging/provisioning
  AUTOMASAPI_APPLY_DB=1     Apply DB grants using issabel mysqlrootpwd
EOF
}

main() {
  need_root
  mkdir -p "$LOG_ROOT"
  case "${1:-}" in
    --help|-h) usage; exit 0 ;;
    --activate) acquire_lock; activate; exit 0 ;;
    --remove-legacy) acquire_lock; remove_legacy; exit 0 ;;
    "") ;;
    *) die "Unknown option: $1" ;;
  esac

  acquire_lock
  validate_prereqs
  create_dirs
  backup_legacy_and_existing
  deploy_files
  apply_permissions
  configure_database
  install_apache_conf
  disable_legacy_http
  validate_replacement
  print_activation_gate
}

main "$@"
