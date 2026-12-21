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
  ensure_missing_config_keys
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

read_config_value() {
  local key="$1"
  local conf="${CONFIG_ROOT}/automasapi.conf"
  awk -F= -v k="$key" '
    $0 ~ "^[[:space:]]*" k "=" {
      sub(/^[^=]*=/, "", $0)
      gsub(/\r$/, "", $0)
      print $0
    }
  ' "$conf" | tail -n1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

is_placeholder_value() {
  local value="${1:-}"
  value="$(printf '%s' "$value" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [[ -z "$value" || "$value" == CHANGE_ME* ]]
}

append_config_key_if_missing() {
  local key="$1"
  local line="$2"
  local conf="${CONFIG_ROOT}/automasapi.conf"
  if ! grep -Eq "^[[:space:]]*${key}=" "$conf"; then
    printf '%s\n' "$line" >>"$conf"
    log "Added missing config key ${key} without changing existing settings"
  fi
}

set_config_key_if_placeholder() {
  local key="$1"
  local value="$2"
  local conf="${CONFIG_ROOT}/automasapi.conf"
  local current
  current="$(read_config_value "$key")"
  if grep -Eq "^[[:space:]]*${key}=" "$conf"; then
    if is_placeholder_value "$current"; then
      awk -v k="$key" -v v="$value" '
        BEGIN { done=0 }
        $0 ~ "^[[:space:]]*" k "=" {
          if (!done) { print k "=" v; done=1; next }
        }
        { print }
        END { if (!done) print k "=" v }
      ' "$conf" >"${conf}.tmp"
      mv "${conf}.tmp" "$conf"
      log "Filled placeholder config key ${key}"
    fi
  else
    printf '%s\n' "${key}=${value}" >>"$conf"
    log "Added missing config key ${key}"
  fi
}

ensure_missing_config_keys() {
  local conf="${CONFIG_ROOT}/automasapi.conf"
  [[ -f "$conf" ]] || return 0
  # Append only absent keys. Existing credentials, JWT, allowlists and repair
  # secrets are never rewritten.
  append_config_key_if_missing "automasapi_cdr_db_name" "automasapi_cdr_db_name=asteriskcdrdb"
  append_config_key_if_missing "automasapi_cdr_db_timeout" "automasapi_cdr_db_timeout=60"
  append_config_key_if_missing "automasapi_cdr_repair" "automasapi_cdr_repair=disabled"
  append_config_key_if_missing "automasapi_cdr_maint_db_user" "automasapi_cdr_maint_db_user=automasapi_maint"
  append_config_key_if_missing "automasapi_cdr_maint_db_pass" "automasapi_cdr_maint_db_pass="
  append_config_key_if_missing "automasapi_cdr_repair_approval_token" "automasapi_cdr_repair_approval_token="
}

generate_secret() {
  php -r 'echo bin2hex(random_bytes(32));'
}

sql_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e "s/'/''/g"
}

quote_mysql_cnf() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  printf '"%s"' "$value"
}

mysql_with_defaults() {
  local user="$1" pass="$2"
  shift 2
  local cnf rc=0
  cnf="$(mktemp)"
  chmod 0600 "$cnf"
  {
    printf '%s\n' '[client]'
    printf 'user=%s\n' "$(quote_mysql_cnf "$user")"
    printf 'password=%s\n' "$(quote_mysql_cnf "$pass")"
    printf '%s\n' 'host=localhost'
  } >"$cnf"
  mysql --defaults-extra-file="$cnf" "$@" || rc=$?
  rm -f "$cnf"
  return "$rc"
}

mysql_root_sql() {
  local rootpw="$1"
  local sql="$2"
  printf '%s\n' "$sql" | mysql_with_defaults root "$rootpw"
}

mysql_root_query() {
  local rootpw="$1"
  local sql="$2"
  printf '%s\n' "$sql" | mysql_with_defaults root "$rootpw" --batch --skip-column-names
}

mysql_user_exists() {
  local rootpw="$1" user="$2"
  local count
  count="$(mysql_root_query "$rootpw" "SELECT COUNT(*) FROM mysql.user WHERE User='$(sql_escape "$user")' AND Host='localhost'")" || return 2
  count="$(printf '%s' "$count" | tr -d '[:space:]')"
  [[ "$count" == "1" ]]
}

set_mysql_password() {
  local rootpw="$1" user="$2" pass="$3"
  local esc_user esc_pass
  esc_user="$(sql_escape "$user")"
  esc_pass="$(sql_escape "$pass")"
  if mysql_root_sql "$rootpw" "ALTER USER '${esc_user}'@'localhost' IDENTIFIED BY '${esc_pass}'"; then
    return 0
  fi
  if mysql_root_sql "$rootpw" "SET PASSWORD FOR '${esc_user}'@'localhost' = PASSWORD('${esc_pass}')"; then
    return 0
  fi
  mysql_root_sql "$rootpw" "SET PASSWORD FOR '${esc_user}'@'localhost' = '${esc_pass}'"
}

provision_cdr_maintenance() {
  local conf="${CONFIG_ROOT}/automasapi.conf"
  [[ -f "$conf" ]] || die "Missing ${conf}"
  if [[ "${AUTOMASAPI_SKIP_CDR_MAINT:-0}" == "1" ]]; then
    log "Skipping CDR maintenance provisioning (AUTOMASAPI_SKIP_CDR_MAINT=1)"
    return 0
  fi

  log "Provisioning dedicated CDR maintenance account and approval secret"
  ensure_missing_config_keys

  local maint_user maint_pass approval_token repair_flag cdr_db rootpw
  local generated_pass=0 generated_token=0 first_provision=0 user_exists=0 exists_rc=0
  maint_user="$(read_config_value automasapi_cdr_maint_db_user)"
  maint_pass="$(read_config_value automasapi_cdr_maint_db_pass)"
  approval_token="$(read_config_value automasapi_cdr_repair_approval_token)"
  repair_flag="$(read_config_value automasapi_cdr_repair)"
  cdr_db="$(read_config_value automasapi_cdr_db_name)"
  [[ -n "$cdr_db" ]] || cdr_db="asteriskcdrdb"

  if is_placeholder_value "$maint_user"; then
    maint_user="automasapi_maint"
    set_config_key_if_placeholder "automasapi_cdr_maint_db_user" "$maint_user"
  fi
  if [[ ! "$maint_user" =~ ^[A-Za-z0-9_]+$ ]]; then
    die "Invalid automasapi_cdr_maint_db_user"
  fi
  if [[ ! "$cdr_db" =~ ^[A-Za-z0-9_]+$ ]]; then
    die "Invalid automasapi_cdr_db_name"
  fi
  if [[ "$maint_pass" == *$'\n'* || "$approval_token" == *$'\n'* ]]; then
    die "CDR maintenance secrets must be single-line values"
  fi

  if is_placeholder_value "$maint_pass"; then
    maint_pass="$(generate_secret)"
    generated_pass=1
    first_provision=1
  fi
  if is_placeholder_value "$approval_token"; then
    approval_token="$(generate_secret)"
    generated_token=1
    first_provision=1
  fi

  rootpw="$(awk -F= '/^mysqlrootpwd=/{sub(/^[^=]*=/, "", $0); print $0}' /etc/issabel.conf | tail -n1 | tr -d '\r')"
  if [[ -z "$rootpw" ]]; then
    log "ERROR: mysqlrootpwd missing; CDR maintenance account was not provisioned"
    return 0
  fi

  local esc_user esc_pass esc_db
  esc_user="$(sql_escape "$maint_user")"
  esc_pass="$(sql_escape "$maint_pass")"
  esc_db="$(sql_escape "$cdr_db")"

  if ! mysql_root_query "$rootpw" "SELECT 1" >/dev/null; then
    log "ERROR: unable to authenticate to MariaDB as root; CDR maintenance account was not provisioned"
    return 0
  fi

  if mysql_user_exists "$rootpw" "$maint_user"; then
    user_exists=1
  else
    exists_rc=$?
    if [[ "$exists_rc" -eq 2 ]]; then
      log "ERROR: unable to inspect the CDR maintenance account; existing credentials were preserved"
      return 0
    fi
  fi

  if [[ "$user_exists" -eq 0 ]]; then
    if ! mysql_root_sql "$rootpw" "CREATE USER '${esc_user}'@'localhost' IDENTIFIED BY '${esc_pass}'"; then
      log "ERROR: unable to create the CDR maintenance account"
      return 0
    fi
  elif [[ "$generated_pass" -eq 1 ]]; then
    # Config had no usable password. Align the local account to a newly generated secret.
    if ! set_mysql_password "$rootpw" "$maint_user" "$maint_pass"; then
      log "ERROR: unable to set the CDR maintenance account password"
      return 0
    fi
  fi

  if ! mysql_root_sql "$rootpw" "GRANT SELECT, ALTER ON \`${esc_db}\`.cdr TO '${esc_user}'@'localhost'"; then
    log "ERROR: unable to grant table-level CDR maintenance permissions"
    return 0
  fi
  if ! mysql_root_sql "$rootpw" "GRANT SELECT ON information_schema.* TO '${esc_user}'@'localhost'"; then
    log "WARNING: information_schema SELECT grant was not applied; CDR table inspection still uses SHOW commands"
  fi
  mysql_root_sql "$rootpw" "FLUSH PRIVILEGES" >/dev/null || true

  if ! mysql_with_defaults "$maint_user" "$maint_pass" --batch --skip-column-names -e "SELECT 1" "$cdr_db" >/dev/null; then
    log "ERROR: CDR maintenance account login failed; existing password was preserved"
    return 0
  fi

  if [[ "$generated_pass" -eq 1 ]]; then
    set_config_key_if_placeholder "automasapi_cdr_maint_db_pass" "$maint_pass"
  fi
  if [[ "$generated_token" -eq 1 ]]; then
    set_config_key_if_placeholder "automasapi_cdr_repair_approval_token" "$approval_token"
  fi

  # First-time provisioning makes repair available to authenticated admins.
  # An operator-set disabled flag is preserved when credentials were already present.
  # ALTER still requires explicit client confirmation; the server secret is not approval.
  if [[ "$first_provision" -eq 1 ]]; then
    if [[ -z "$repair_flag" || "$repair_flag" == "disabled" ]]; then
      awk -v v="enabled" '
        BEGIN { done=0 }
        $0 ~ "^[[:space:]]*automasapi_cdr_repair=" {
          if (!done) { print "automasapi_cdr_repair=" v; done=1; next }
        }
        { print }
        END { if (!done) print "automasapi_cdr_repair=" v }
      ' "$conf" >"${conf}.tmp"
      mv "${conf}.tmp" "$conf"
      log "Enabled CDR repair after first-time maintenance provisioning"
    fi
  elif [[ "$repair_flag" == "disabled" ]]; then
    log "Preserving automasapi_cdr_repair=disabled"
  fi

  chown root:"$(detect_web_group "$(detect_web_user)")" "$conf"
  chmod 0640 "$conf"
  log "CDR maintenance account and grants are in place"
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
     - CDR maintenance credentials and the repair approval secret are provisioned by the installer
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
  AUTOMASAPI_SKIP_DB=1            Skip API DB messaging/provisioning
  AUTOMASAPI_APPLY_DB=1           Apply API DB grants using issabel mysqlrootpwd
  AUTOMASAPI_SKIP_CDR_MAINT=1     Skip CDR maintenance account provisioning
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
  ensure_missing_config_keys
  apply_permissions
  configure_database
  provision_cdr_maintenance
  apply_permissions
  install_apache_conf
  disable_legacy_http
  validate_replacement
  print_activation_gate
}

main "$@"
