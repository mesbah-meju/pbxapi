# Shared Automas API installer helpers. Sourced by install/update/rollback/uninstall.
# shellcheck shell=bash

APP_ROOT="${APP_ROOT:-/opt/automasapi}"
CONFIG_ROOT="${CONFIG_ROOT:-/etc/automasapi}"
RUNTIME_ROOT="${RUNTIME_ROOT:-/var/lib/automasapi}"
LOG_ROOT="${LOG_ROOT:-/var/log/automasapi}"
BACKUP_ROOT="${BACKUP_ROOT:-/var/lib/automasapi/backups}"
STATE_DIR="${STATE_DIR:-/var/lib/automasapi/install-state}"
SHARE_ROOT="${SHARE_ROOT:-/usr/local/share/automasapi}"
CTL_PATH="${CTL_PATH:-/usr/local/sbin/automasapi-ctl}"
LEGACY_API="/var/www/html/pbxapi"
BACKUP_RETAIN="${BACKUP_RETAIN:-5}"
ORIGINAL_LEGACY_BACKUP="${ORIGINAL_LEGACY_BACKUP:-${BACKUP_ROOT}/original-issabel-pbxapi}"
QUARANTINE_ROOT="${QUARANTINE_ROOT:-${RUNTIME_ROOT}/quarantine}"
NATIVE_THEME_STORE="${NATIVE_THEME_STORE:-${RUNTIME_ROOT}/themes/native}"

if ! declare -F log >/dev/null 2>&1; then
  log() { echo "$*"; }
fi
if ! declare -F die >/dev/null 2>&1; then
  die() { echo "ERROR: $*" >&2; exit 1; }
fi

OS_ID=""
OS_VERSION_ID=""
PKG_MGR=""
APACHE_BIN=""
APACHE_SERVICE=""
APACHE_CONF_DIR=""
APACHE_CONF=""
WEB_USER=""
WEB_GROUP=""
MYSQL_BIN=""
PHP_BIN=""
PUBLIC_NAME=""
PUBLIC_ROOT=""
PUBLIC_URL_PATH=""
LEGACY_DENY_CONF=""

os_release_value() {
  local key="$1"
  local file="${2:-/etc/os-release}"
  [[ -f "$file" ]] || return 0
  awk -F= -v k="$key" '
    $1==k {
      sub(/^[^=]*=/, "", $0)
      gsub(/\r$/, "", $0)
      gsub(/^"/, "", $0)
      gsub(/"$/, "", $0)
      print $0
      exit
    }
  ' "$file"
}

detect_os() {
  OS_ID="unknown"
  OS_VERSION_ID=""
  if [[ -f /etc/os-release ]]; then
    # Parse os-release without sourcing it. Sourcing would overwrite the
    # application VERSION variable with the OS VERSION string.
    OS_ID="$(os_release_value ID)"
    OS_VERSION_ID="$(os_release_value VERSION_ID)"
    [[ -n "$OS_ID" ]] || OS_ID="unknown"
  fi
  if command -v dnf >/dev/null 2>&1; then
    PKG_MGR="dnf"
  elif command -v yum >/dev/null 2>&1; then
    PKG_MGR="yum"
  elif command -v apt-get >/dev/null 2>&1; then
    PKG_MGR="apt-get"
  else
    PKG_MGR=""
  fi
}

detect_web_user() {
  local apache_user=""
  if [[ -f /etc/httpd/conf.d/issabel.conf ]]; then
    apache_user="$(awk 'BEGIN{IGNORECASE=1} /^[[:space:]]*User[[:space:]]+/ {print $2; exit}' /etc/httpd/conf.d/issabel.conf | tr -d '\r')"
  fi
  if [[ -n "$apache_user" ]] && id "$apache_user" >/dev/null 2>&1; then
    echo "$apache_user"
    return
  fi
  if id asterisk >/dev/null 2>&1 && [[ -d /var/www/html/themes ]]; then
    echo asterisk
    return
  fi
  if id apache >/dev/null 2>&1; then echo apache; return; fi
  if id www-data >/dev/null 2>&1; then echo www-data; return; fi
  if id nginx >/dev/null 2>&1; then echo nginx; return; fi
  echo apache
}

detect_web_group() {
  local u="$1"
  id -gn "$u" 2>/dev/null || echo "$u"
}

detect_apache() {
  if command -v httpd >/dev/null 2>&1; then
    APACHE_BIN="httpd"
    APACHE_SERVICE="httpd"
  elif command -v apache2 >/dev/null 2>&1; then
    APACHE_BIN="apache2"
    APACHE_SERVICE="apache2"
  else
    APACHE_BIN=""
    APACHE_SERVICE=""
  fi
  if [[ -d /etc/httpd/conf.d ]]; then
    APACHE_CONF_DIR="/etc/httpd/conf.d"
  elif [[ -d /etc/apache2/conf-available ]]; then
    APACHE_CONF_DIR="/etc/apache2/conf-available"
  else
    APACHE_CONF_DIR=""
  fi
}

detect_runtime() {
  WEB_USER="$(detect_web_user)"
  WEB_GROUP="$(detect_web_group "$WEB_USER")"
  PHP_BIN="$(command -v php || true)"
  if command -v mysql >/dev/null 2>&1; then
    MYSQL_BIN="mysql"
  elif command -v mariadb >/dev/null 2>&1; then
    MYSQL_BIN="mariadb"
  else
    MYSQL_BIN=""
  fi
  detect_apache
}

php_has_module() {
  local mod="$1"
  [[ -n "$PHP_BIN" ]] || return 1
  "$PHP_BIN" -m 2>/dev/null | grep -qi "^${mod}$"
}

missing_php_modules() {
  local missing=()
  local mod
  for mod in pdo_mysql json mbstring; do
    php_has_module "$mod" || missing+=("$mod")
  done
  printf '%s\n' "${missing[@]:-}"
}

install_packages() {
  detect_os
  detect_runtime
  local pkgs=()
  local need_install=0

  if [[ -z "$APACHE_BIN" ]]; then
    need_install=1
    if [[ "$PKG_MGR" == "apt-get" ]]; then pkgs+=(apache2); else pkgs+=(httpd); fi
  fi
  if [[ -z "$PHP_BIN" ]]; then
    need_install=1
    pkgs+=(php)
  fi
  if [[ -z "$MYSQL_BIN" ]]; then
    need_install=1
    if [[ "$PKG_MGR" == "apt-get" ]]; then pkgs+=(mariadb-client); else pkgs+=(mariadb); fi
  fi
  if ! command -v sox >/dev/null 2>&1; then
    need_install=1
    pkgs+=(sox)
  fi
  if ! command -v tar >/dev/null 2>&1; then
    need_install=1
    pkgs+=(tar)
  fi
  if ! command -v auditctl >/dev/null 2>&1 && [[ ! -d /etc/audit ]]; then
    need_install=1
    if [[ "$PKG_MGR" == "apt-get" ]]; then pkgs+=(auditd); else pkgs+=(audit); fi
  fi
  if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then
    need_install=1
    pkgs+=(coreutils)
  fi

  if [[ -n "$PHP_BIN" ]]; then
    php_has_module pdo_mysql || { need_install=1; [[ "$PKG_MGR" == "apt-get" ]] && pkgs+=(php-mysql) || pkgs+=(php-mysqlnd); }
    php_has_module json || { need_install=1; [[ "$PKG_MGR" == "apt-get" ]] && pkgs+=(php-json) || pkgs+=(php-json); }
    php_has_module mbstring || { need_install=1; pkgs+=(php-mbstring); }
  else
    need_install=1
    if [[ "$PKG_MGR" == "apt-get" ]]; then
      pkgs+=(php-mysql php-json php-mbstring)
    else
      pkgs+=(php-mysqlnd php-json php-mbstring)
    fi
  fi

  if [[ "$need_install" -eq 0 ]]; then
    return 0
  fi
  [[ -n "$PKG_MGR" ]] || die "Required packages are missing and no supported package manager was found"
  log "Installing required packages: ${pkgs[*]}"
  if [[ "$PKG_MGR" == "apt-get" ]]; then
    apt-get update -y
    DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}"
  else
    "$PKG_MGR" install -y "${pkgs[@]}"
  fi
  detect_runtime
}

require_stack() {
  [[ -f /etc/issabel.conf ]] || die "/etc/issabel.conf not found (Issabel required)"
  [[ -n "$PHP_BIN" ]] || die "php missing"
  [[ -n "$APACHE_BIN" ]] || die "Apache missing"
  [[ -n "$MYSQL_BIN" ]] || die "MariaDB/MySQL client missing"
  "$PHP_BIN" -r 'exit(version_compare(PHP_VERSION, "7.4.0", ">=") ? 0 : 1);' \
    || die "PHP 7.4+ required"
  php_has_module pdo_mysql || die "PHP pdo_mysql extension missing"
  php_has_module json || die "PHP json extension missing"
  php_has_module mbstring || die "PHP mbstring extension missing"
  command -v asterisk >/dev/null 2>&1 || log "WARNING: asterisk binary not found in PATH"
  grep -Eq '^amiadminpwd=.+' /etc/issabel.conf || die "amiadminpwd missing in /etc/issabel.conf"
  grep -Eq '^mysqlrootpwd=.+' /etc/issabel.conf || die "mysqlrootpwd missing in /etc/issabel.conf"
}

issabel_value() {
  local key="$1"
  awk -F= -v k="$key" '$1==k {sub(/^[^=]*=/, "", $0); gsub(/\r$/, "", $0); print $0}' /etc/issabel.conf | tail -n1
}

read_config_value() {
  local key="$1"
  local conf="${CONFIG_ROOT}/automasapi.conf"
  [[ -f "$conf" ]] || return 0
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

config_has_live_placeholders() {
  local conf="${1:-${CONFIG_ROOT}/automasapi.conf}"
  [[ -f "$conf" ]] || return 1
  awk '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*;/ { next }
    /^[[:space:]]*$/ { next }
    /CHANGE_ME/ { found=1 }
    END { exit found ? 0 : 1 }
  ' "$conf"
}

append_config_key_if_missing() {
  local key="$1"
  local line="$2"
  local conf="${CONFIG_ROOT}/automasapi.conf"
  if ! grep -Eq "^[[:space:]]*${key}=" "$conf"; then
    printf '%s\n' "$line" >>"$conf"
  fi
}

set_config_key() {
  local key="$1"
  local value="$2"
  local conf="${CONFIG_ROOT}/automasapi.conf"
  local tmp mode
  [[ -f "$conf" ]] || die "Missing ${conf}"
  tmp="$(mktemp "${conf}.XXXXXX")"
  if grep -Eq "^[[:space:]]*${key}=" "$conf"; then
    awk -v k="$key" -v v="$value" '
      BEGIN { done=0 }
      $0 ~ "^[[:space:]]*" k "=" {
        if (!done) { print k "=" v; done=1; next }
      }
      { print }
      END { if (!done) print k "=" v }
    ' "$conf" >"$tmp"
  else
    cat "$conf" >"$tmp"
    printf '%s\n' "${key}=${value}" >>"$tmp"
  fi
  mode="$(stat -c '%a' "$conf" 2>/dev/null || echo 640)"
  chmod "$mode" "$tmp"
  mv -f "$tmp" "$conf"
}

set_config_key_if_placeholder() {
  local key="$1"
  local value="$2"
  local current
  current="$(read_config_value "$key")"
  if is_placeholder_value "$current"; then
    set_config_key "$key" "$value"
  fi
}

valid_public_name() {
  [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_-]{0,31}$ ]]
}

resolve_public_name() {
  local requested="${1:-}"
  local existing=""
  if [[ -f "${CONFIG_ROOT}/automasapi.conf" ]]; then
    existing="$(read_config_value automasapi_public_name)"
  fi
  if [[ -z "$existing" && -f "${STATE_DIR}/public_name" ]]; then
    existing="$(tr -d '[:space:]' <"${STATE_DIR}/public_name")"
  fi
  if [[ -z "$existing" && -d "$APP_ROOT" && -d /var/www/html/automasapi ]]; then
    existing="automasapi"
  fi
  if [[ -n "$requested" ]]; then
    valid_public_name "$requested" || die "Invalid public API name: ${requested}"
    if [[ -n "$existing" && "$existing" != "$requested" && -d "$APP_ROOT" ]]; then
      die "Existing installation uses /${existing}; updates cannot change the public API URL"
    fi
    PUBLIC_NAME="$requested"
  elif [[ -n "$existing" ]]; then
    PUBLIC_NAME="$existing"
  else
    PUBLIC_NAME="pbxapi"
  fi
  PUBLIC_ROOT="/var/www/html/${PUBLIC_NAME}"
  PUBLIC_URL_PATH="/${PUBLIC_NAME}"
  if [[ -n "$APACHE_CONF_DIR" ]]; then
    APACHE_CONF="${APACHE_CONF_DIR}/automasapi.conf"
    LEGACY_DENY_CONF="${APACHE_CONF_DIR}/automasapi-legacy-pbxapi-deny.conf"
  fi
}

generate_secret() {
  php -r 'echo bin2hex(random_bytes(32));'
}

generate_jwt_secret() {
  php -r 'echo base64_encode(random_bytes(32));'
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
  "$MYSQL_BIN" --defaults-extra-file="$cnf" "$@" || rc=$?
  rm -f "$cnf"
  return "$rc"
}

mysql_root_sql() {
  printf '%s\n' "$2" | mysql_with_defaults root "$1"
}

mysql_root_query() {
  printf '%s\n' "$2" | mysql_with_defaults root "$1" --batch --skip-column-names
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

ensure_missing_config_keys() {
  local conf="${CONFIG_ROOT}/automasapi.conf"
  [[ -f "$conf" ]] || return 0
  append_config_key_if_missing "automasapi_public_name" "automasapi_public_name=${PUBLIC_NAME}"
  append_config_key_if_missing "automasapi_public_root" "automasapi_public_root=${PUBLIC_ROOT}"
  append_config_key_if_missing "automasapi_cdr_db_name" "automasapi_cdr_db_name=asteriskcdrdb"
  append_config_key_if_missing "automasapi_cdr_db_timeout" "automasapi_cdr_db_timeout=60"
  append_config_key_if_missing "automasapi_cdr_repair" "automasapi_cdr_repair=disabled"
  append_config_key_if_missing "automasapi_cdr_maint_db_user" "automasapi_cdr_maint_db_user=automasapi_maint"
  append_config_key_if_missing "automasapi_cdr_maint_db_pass" "automasapi_cdr_maint_db_pass="
  append_config_key_if_missing "automasapi_cdr_repair_approval_token" "automasapi_cdr_repair_approval_token="
  append_config_key_if_missing "automasapi_cdr_report_db_user" "automasapi_cdr_report_db_user=automasapi_report"
  append_config_key_if_missing "automasapi_cdr_report_db_pass" "automasapi_cdr_report_db_pass="
  append_config_key_if_missing "automasapi_cdr_report_max_connections" "automasapi_cdr_report_max_connections=4"
  append_config_key_if_missing "automasapi_cdr_report_max_days" "automasapi_cdr_report_max_days=92"
  append_config_key_if_missing "automasapi_cdr_recording_dir" "automasapi_cdr_recording_dir=/var/spool/asterisk/monitor"
  append_config_key_if_missing "automasapi_originate_contexts" "automasapi_originate_contexts="
  append_config_key_if_missing "automasapi_require_https" "automasapi_require_https=0"
  append_config_key_if_missing "automasapi_allowed_ips" "automasapi_allowed_ips="
  append_config_key_if_missing "automasapi_security_alert_url" "automasapi_security_alert_url="
  if ! grep -Eq '^[[:space:]]*automasapi_ip_filter=' "$conf"; then
    if [[ -n "$(read_config_value automasapi_allowed_ips)" ]]; then
      append_config_key_if_missing "automasapi_ip_filter" "automasapi_ip_filter=enabled"
    else
      append_config_key_if_missing "automasapi_ip_filter" "automasapi_ip_filter=disabled"
    fi
  fi
}

provision_runtime_secrets() {
  local db_user db_pass jwt
  db_user="$(read_config_value automasapi_db_user)"
  db_pass="$(read_config_value automasapi_db_pass)"
  jwt="$(read_config_value automasapi_jwt_secret)"
  if is_placeholder_value "$db_user"; then
    set_config_key "automasapi_db_user" "automasapi"
  fi
  if is_placeholder_value "$db_pass"; then
    set_config_key "automasapi_db_pass" "$(generate_secret)"
    log "Generated database password"
  fi
  if is_placeholder_value "$jwt"; then
    set_config_key "automasapi_jwt_secret" "$(generate_jwt_secret)"
    log "Generated JWT secret"
  fi
}

provision_api_database() {
  local rootpw db_user db_pass db_name cdr_db
  local generated=0 user_exists=0 exists_rc=0
  rootpw="$(issabel_value mysqlrootpwd)"
  db_user="$(read_config_value automasapi_db_user)"
  db_pass="$(read_config_value automasapi_db_pass)"
  db_name="$(read_config_value automasapi_db_name)"
  cdr_db="$(read_config_value automasapi_cdr_db_name)"
  [[ -n "$db_name" ]] || db_name="asterisk"
  [[ -n "$cdr_db" ]] || cdr_db="asteriskcdrdb"
  [[ "$db_user" =~ ^[A-Za-z0-9_]+$ ]] || die "Invalid automasapi_db_user"
  [[ "$db_name" =~ ^[A-Za-z0-9_]+$ ]] || die "Invalid automasapi_db_name"
  [[ "$cdr_db" =~ ^[A-Za-z0-9_]+$ ]] || die "Invalid automasapi_cdr_db_name"
  is_placeholder_value "$db_pass" && die "Database password was not generated"
  [[ "$db_user" != "root" ]] || die "Refusing to use MySQL root as the API database user"

  mysql_root_query "$rootpw" "SELECT 1" >/dev/null || die "Unable to authenticate to MariaDB as root"

  if mysql_user_exists "$rootpw" "$db_user"; then
    user_exists=1
  else
    exists_rc=$?
    [[ "$exists_rc" -ne 2 ]] || die "Unable to inspect API database user"
  fi

  if [[ "$user_exists" -eq 0 ]]; then
    mysql_root_sql "$rootpw" "CREATE USER '$(sql_escape "$db_user")'@'localhost' IDENTIFIED BY '$(sql_escape "$db_pass")'" \
      || die "Unable to create API database user"
  elif ! mysql_with_defaults "$db_user" "$db_pass" --batch --skip-column-names -e "SELECT 1" >/dev/null; then
    die "Existing API database credentials do not match the configured password; refusing to rotate"
  fi

  mysql_root_sql "$rootpw" "GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, INDEX ON \`${db_name}\`.* TO '$(sql_escape "$db_user")'@'localhost'"
  mysql_root_sql "$rootpw" "GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, INDEX ON \`${cdr_db}\`.* TO '$(sql_escape "$db_user")'@'localhost'"
  mysql_root_sql "$rootpw" "FLUSH PRIVILEGES" >/dev/null || true
  mysql_with_defaults "$db_user" "$db_pass" --batch --skip-column-names -e "SELECT 1" "$db_name" >/dev/null \
    || die "API database login failed"
  log "API database user and least-privilege grants are in place"
}

provision_cdr_maintenance() {
  local conf="${CONFIG_ROOT}/automasapi.conf"
  [[ -f "$conf" ]] || die "Missing ${conf}"
  if [[ "${AUTOMASAPI_SKIP_CDR_MAINT:-0}" == "1" ]]; then
    log "Skipping CDR maintenance provisioning (AUTOMASAPI_SKIP_CDR_MAINT=1)"
    return 0
  fi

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
  [[ "$maint_user" =~ ^[A-Za-z0-9_]+$ ]] || die "Invalid automasapi_cdr_maint_db_user"
  [[ "$cdr_db" =~ ^[A-Za-z0-9_]+$ ]] || die "Invalid automasapi_cdr_db_name"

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

  rootpw="$(issabel_value mysqlrootpwd)"
  [[ -n "$rootpw" ]] || die "mysqlrootpwd missing"

  local esc_user esc_pass esc_db
  esc_user="$(sql_escape "$maint_user")"
  esc_pass="$(sql_escape "$maint_pass")"
  esc_db="$(sql_escape "$cdr_db")"

  mysql_root_query "$rootpw" "SELECT 1" >/dev/null || die "Unable to authenticate to MariaDB as root"

  if mysql_user_exists "$rootpw" "$maint_user"; then
    user_exists=1
  else
    exists_rc=$?
    [[ "$exists_rc" -ne 2 ]] || die "Unable to inspect the CDR maintenance account"
  fi

  if [[ "$user_exists" -eq 0 ]]; then
    mysql_root_sql "$rootpw" "CREATE USER '${esc_user}'@'localhost' IDENTIFIED BY '${esc_pass}'" \
      || die "Unable to create the CDR maintenance account"
  elif [[ "$generated_pass" -eq 1 ]]; then
    set_mysql_password "$rootpw" "$maint_user" "$maint_pass" \
      || die "Unable to set the CDR maintenance account password"
  fi

  mysql_root_sql "$rootpw" "GRANT SELECT, ALTER ON \`${esc_db}\`.cdr TO '${esc_user}'@'localhost'" \
    || die "Unable to grant table-level CDR maintenance permissions"
  mysql_root_sql "$rootpw" "FLUSH PRIVILEGES" >/dev/null || true

  mysql_with_defaults "$maint_user" "$maint_pass" --batch --skip-column-names -e "SELECT 1" "$cdr_db" >/dev/null \
    || die "CDR maintenance account login failed; existing password was preserved"

  if [[ "$generated_pass" -eq 1 ]]; then
    set_config_key_if_placeholder "automasapi_cdr_maint_db_pass" "$maint_pass"
  fi
  if [[ "$generated_token" -eq 1 ]]; then
    set_config_key_if_placeholder "automasapi_cdr_repair_approval_token" "$approval_token"
  fi

  if [[ "$first_provision" -eq 1 ]]; then
    if [[ -z "$repair_flag" || "$repair_flag" == "disabled" ]]; then
      set_config_key "automasapi_cdr_repair" "enabled"
    fi
  fi
  log "CDR maintenance account and grants are in place"
}

# Read-only account for direct PBX CDR reports (/callsummary, /calllogs, /callrecording).
# SELECT on the cdr table plus CREATE TEMPORARY TABLES only; no INSERT/UPDATE/DELETE/ALTER
# on real tables. MAX_USER_CONNECTIONS caps concurrent report load independently of the
# API and Go CDR accounts.
provision_cdr_report_account() {
  local conf="${CONFIG_ROOT}/automasapi.conf"
  [[ -f "$conf" ]] || die "Missing ${conf}"
  if [[ "${AUTOMASAPI_SKIP_CDR_REPORT:-0}" == "1" ]]; then
    log "Skipping CDR report account provisioning (AUTOMASAPI_SKIP_CDR_REPORT=1)"
    return 0
  fi

  ensure_missing_config_keys

  local report_user report_pass max_conn cdr_db rootpw
  local generated_pass=0 user_exists=0 exists_rc=0
  report_user="$(read_config_value automasapi_cdr_report_db_user)"
  report_pass="$(read_config_value automasapi_cdr_report_db_pass)"
  max_conn="$(read_config_value automasapi_cdr_report_max_connections)"
  cdr_db="$(read_config_value automasapi_cdr_db_name)"
  [[ -n "$cdr_db" ]] || cdr_db="asteriskcdrdb"

  if is_placeholder_value "$report_user"; then
    report_user="automasapi_report"
    set_config_key_if_placeholder "automasapi_cdr_report_db_user" "$report_user"
  fi
  [[ "$report_user" =~ ^[A-Za-z0-9_]+$ ]] || die "Invalid automasapi_cdr_report_db_user"
  [[ "$report_user" != "root" ]] || die "Refusing to use MySQL root as the CDR report user"
  [[ "$report_user" != "$(read_config_value automasapi_db_user)" ]] \
    || die "automasapi_cdr_report_db_user must differ from automasapi_db_user"
  [[ "$report_user" != "$(read_config_value automasapi_cdr_maint_db_user)" ]] \
    || die "automasapi_cdr_report_db_user must differ from automasapi_cdr_maint_db_user"
  [[ "$cdr_db" =~ ^[A-Za-z0-9_]+$ ]] || die "Invalid automasapi_cdr_db_name"
  if [[ ! "$max_conn" =~ ^[0-9]+$ ]] || (( max_conn < 1 || max_conn > 50 )); then
    max_conn=4
    set_config_key "automasapi_cdr_report_max_connections" "$max_conn"
  fi

  if is_placeholder_value "$report_pass"; then
    report_pass="$(generate_secret)"
    generated_pass=1
  fi

  rootpw="$(issabel_value mysqlrootpwd)"
  [[ -n "$rootpw" ]] || die "mysqlrootpwd missing"

  local esc_user esc_pass esc_db
  esc_user="$(sql_escape "$report_user")"
  esc_pass="$(sql_escape "$report_pass")"
  esc_db="$(sql_escape "$cdr_db")"

  mysql_root_query "$rootpw" "SELECT 1" >/dev/null || die "Unable to authenticate to MariaDB as root"

  if mysql_user_exists "$rootpw" "$report_user"; then
    user_exists=1
  else
    exists_rc=$?
    [[ "$exists_rc" -ne 2 ]] || die "Unable to inspect the CDR report account"
  fi

  if [[ "$user_exists" -eq 0 ]]; then
    mysql_root_sql "$rootpw" "CREATE USER '${esc_user}'@'localhost' IDENTIFIED BY '${esc_pass}'" \
      || die "Unable to create the CDR report account"
  elif [[ "$generated_pass" -eq 1 ]]; then
    set_mysql_password "$rootpw" "$report_user" "$report_pass" \
      || die "Unable to set the CDR report account password"
  fi

  mysql_root_sql "$rootpw" "GRANT SELECT ON \`${esc_db}\`.cdr TO '${esc_user}'@'localhost'" \
    || die "Unable to grant CDR report SELECT permission"
  mysql_root_sql "$rootpw" "GRANT CREATE TEMPORARY TABLES ON \`${esc_db}\`.* TO '${esc_user}'@'localhost'" \
    || die "Unable to grant CDR report temporary-table permission"
  if ! mysql_root_sql "$rootpw" "ALTER USER '${esc_user}'@'localhost' WITH MAX_USER_CONNECTIONS ${max_conn}" 2>/dev/null; then
    mysql_root_sql "$rootpw" "GRANT USAGE ON *.* TO '${esc_user}'@'localhost' WITH MAX_USER_CONNECTIONS ${max_conn}" \
      || log "WARNING: could not apply MAX_USER_CONNECTIONS to the CDR report account"
  fi
  mysql_root_sql "$rootpw" "FLUSH PRIVILEGES" >/dev/null || true

  mysql_with_defaults "$report_user" "$report_pass" --batch --skip-column-names -e "SELECT 1 FROM cdr LIMIT 1" "$cdr_db" >/dev/null \
    || die "CDR report account login failed; existing password was preserved"

  if [[ "$generated_pass" -eq 1 ]]; then
    set_config_key_if_placeholder "automasapi_cdr_report_db_pass" "$report_pass"
  fi
  log "CDR report account (read-only, max ${max_conn} connections) and grants are in place"
}

verify_package_integrity() {
  local pkg="$1"
  local digest_file
  [[ -f "${pkg}/checksums.sha256" ]] || die "checksums.sha256 missing — refuse to modify server files"
  digest_file="$(mktemp)"
  grep -E '^[0-9a-fA-F]{64}[[:space:]]' "${pkg}/checksums.sha256" >"$digest_file" || true
  if [[ ! -s "$digest_file" ]]; then
    rm -f "$digest_file"
    die "checksums.sha256 has no digest lines — refuse to modify server files"
  fi
  log "Verifying package checksums before modifying server files"
  if command -v sha256sum >/dev/null 2>&1; then
    (cd "$pkg" && sha256sum -c "$digest_file" >/dev/null) || { rm -f "$digest_file"; die "Package checksum verification failed"; }
  else
    (cd "$pkg" && shasum -a 256 -c "$digest_file" >/dev/null) || { rm -f "$digest_file"; die "Package checksum verification failed"; }
  fi
  rm -f "$digest_file"

  if [[ -f "${pkg}/checksums.sha256.asc" ]]; then
    command -v gpg >/dev/null 2>&1 || die "Package checksum signature present but gpg is missing"
    gpg --verify "${pkg}/checksums.sha256.asc" "${pkg}/checksums.sha256" >/dev/null 2>&1 \
      || die "Package checksum signature verification failed"
  fi
}

backup_path_if_present() {
  local dest="$1" abs="$2" name="$3"
  if [[ -e "$abs" ]]; then
    tar -C / -czf "${dest}/${name}" "${abs#/}"
  fi
}

write_backup() {
  local dest="$1"
  mkdir -p "$dest"
  backup_path_if_present "$dest" "$APP_ROOT" "opt-automasapi.tgz"
  backup_path_if_present "$dest" "$PUBLIC_ROOT" "html-public.tgz"
  backup_path_if_present "$dest" "$CONFIG_ROOT" "etc-automasapi.tgz"
  backup_path_if_present "$dest" "$LEGACY_API" "pbxapi.tgz"
  backup_path_if_present "$dest" "$APACHE_CONF" "apache-automasapi.conf.tgz"
  backup_path_if_present "$dest" "/var/www/html/.htaccess" "html-root.htaccess.tgz"
  if [[ -n "${APACHE_CONF_DIR:-}" ]]; then
    backup_path_if_present "$dest" "${APACHE_CONF_DIR}/zz-automasapi-webroot.conf" "apache-webroot.conf.tgz"
  fi
  backup_path_if_present "$dest" "/etc/fail2ban/jail.d/automasapi.local" "fail2ban-jail.tgz"
  backup_path_if_present "$dest" "/etc/logrotate.d/automasapi" "logrotate.tgz"
  if [[ -d /var/www/html/automasapi && "$PUBLIC_ROOT" != "/var/www/html/automasapi" ]]; then
    backup_path_if_present "$dest" "/var/www/html/automasapi" "html-automasapi.tgz"
  fi
  theme_backup_managed_css "$dest"
  cat >"${dest}/backup.meta" <<EOF
APP_ROOT=${APP_ROOT}
PUBLIC_ROOT=${PUBLIC_ROOT}
PUBLIC_NAME=${PUBLIC_NAME}
CONFIG_ROOT=${CONFIG_ROOT}
EOF
  chmod -R go-rwx "$dest"
}

original_legacy_backup_ready() {
  [[ -f "${ORIGINAL_LEGACY_BACKUP}/pbxapi.tgz" ]]
}

legacy_public_already_replaced() {
  [[ -f "${STATE_DIR}/legacy_replaced" ]] && return 0
  [[ -f "${APP_ROOT}/bootstrap.php" ]] && return 0
  [[ -f "${PUBLIC_ROOT}/index.html" && -f "${APP_ROOT}/VERSION" ]] && return 0
  return 1
}

preserve_original_legacy_backup() {
  mkdir -p "$BACKUP_ROOT" "$STATE_DIR" "$ORIGINAL_LEGACY_BACKUP"
  if original_legacy_backup_ready; then
    printf '%s\n' "$ORIGINAL_LEGACY_BACKUP" >"${STATE_DIR}/original_issabel_backup"
    chmod -R go-rwx "$ORIGINAL_LEGACY_BACKUP"
    log "Preserving original Issabel API backup at ${ORIGINAL_LEGACY_BACKUP}"
    return 0
  fi
  if [[ "$PUBLIC_NAME" != "pbxapi" ]]; then
    return 0
  fi
  if legacy_public_already_replaced; then
    log "WARNING: original Issabel API backup is missing and the public path was already replaced"
    return 0
  fi
  if [[ -d "$LEGACY_API" ]]; then
    log "Capturing original Issabel PBX API backup"
    backup_path_if_present "$ORIGINAL_LEGACY_BACKUP" "$LEGACY_API" "pbxapi.tgz"
    if [[ -f "${LEGACY_API}/.htaccess" ]]; then
      cp -a "${LEGACY_API}/.htaccess" "${ORIGINAL_LEGACY_BACKUP}/pbxapi.htaccess"
    fi
    cat >"${ORIGINAL_LEGACY_BACKUP}/backup.meta" <<EOF
APP_ROOT=${APP_ROOT}
PUBLIC_ROOT=${PUBLIC_ROOT}
PUBLIC_NAME=${PUBLIC_NAME}
CONFIG_ROOT=${CONFIG_ROOT}
LEGACY_API=${LEGACY_API}
EOF
    chmod -R go-rwx "$ORIGINAL_LEGACY_BACKUP"
    printf '%s\n' "$ORIGINAL_LEGACY_BACKUP" >"${STATE_DIR}/original_issabel_backup"
  fi
}

mark_legacy_replaced() {
  mkdir -p "$STATE_DIR"
  touch "${STATE_DIR}/legacy_replaced"
}

backup_path_protected() {
  local path="$1" marker recorded
  [[ -n "$path" ]] || return 1
  [[ "$path" == "$ORIGINAL_LEGACY_BACKUP" ]] && return 0
  for marker in last_backup last_update_backup last_upgrade_backup original_issabel_backup; do
    [[ -f "${STATE_DIR}/${marker}" ]] || continue
    recorded="$(tr -d '[:space:]' <"${STATE_DIR}/${marker}")"
    [[ -n "$recorded" && "$path" == "$recorded" ]] && return 0
  done
  return 1
}

prune_backups() {
  local keep="${BACKUP_RETAIN}"
  [[ -d "$BACKUP_ROOT" ]] || return 0
  local dirs
  mapfile -t dirs < <(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d ! -name 'original-issabel-pbxapi' -printf '%T@ %p\n' 2>/dev/null | sort -nr | awk '{print $2}')
  local i=0
  local d
  for d in "${dirs[@]:-}"; do
    [[ -n "$d" ]] || continue
    i=$((i + 1))
    if [[ "$i" -gt "$keep" ]] && ! backup_path_protected "$d"; then
      rm -rf "$d"
    fi
  done
}

apply_selinux() {
  command -v getenforce >/dev/null 2>&1 || return 0
  local state
  state="$(getenforce 2>/dev/null || true)"
  [[ "$state" == "Enforcing" || "$state" == "Permissive" ]] || return 0
  if command -v restorecon >/dev/null 2>&1; then
    restorecon -RF "$PUBLIC_ROOT" "$APP_ROOT" "$CONFIG_ROOT" "$RUNTIME_ROOT" "$LOG_ROOT" >/dev/null 2>&1 || true
  fi
  if command -v semanage >/dev/null 2>&1; then
    semanage fcontext -a -t httpd_sys_content_t "${PUBLIC_ROOT}(/.*)?" >/dev/null 2>&1 \
      || semanage fcontext -m -t httpd_sys_content_t "${PUBLIC_ROOT}(/.*)?" >/dev/null 2>&1 || true
    restorecon -RF "$PUBLIC_ROOT" >/dev/null 2>&1 || true
  fi
}

apache_access_directives() {
  local gated="$1"
  local ips
  if [[ "$gated" == "1" ]]; then
    printf '%s\n' "    Require all denied"
    return 0
  fi
  ips="$(read_config_value automasapi_allowed_ips)"
  if ip_filter_enabled && [[ -n "$ips" ]]; then
    printf '%s\n' "    <RequireAny>"
    printf '%s\n' "        Require local"
    local IFS=','
    local entry
    for entry in $ips; do
      entry="$(printf '%s' "$entry" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
      [[ -n "$entry" ]] || continue
      printf '        Require ip %s\n' "$entry"
    done
    printf '%s\n' "    </RequireAny>"
  else
    printf '%s\n' "    Require all granted"
  fi
}

https_available() {
  if [[ -f /etc/httpd/conf.d/ssl.conf ]] || [[ -d /etc/apache2/mods-enabled && -e /etc/apache2/mods-enabled/ssl.load ]]; then
    return 0
  fi
  if [[ -n "$APACHE_BIN" ]] && "$APACHE_BIN" -M 2>/dev/null | grep -qi 'ssl_module'; then
    return 0
  fi
  return 1
}

write_apache_conf() {
  local gated="$1"
  local access max_upload require_https
  access="$(apache_access_directives "$gated")"
  max_upload="$(read_config_value automasapi_max_upload_size)"
  [[ "$max_upload" =~ ^[0-9]+$ ]] || max_upload=10485760
  require_https="$(read_config_value automasapi_require_https)"
  mkdir -p "$APACHE_CONF_DIR"
  {
    echo "# Automas API — managed by install.sh"
    echo "# Scoped to the API public directory and private runtime paths."
    echo "<Directory \"${PUBLIC_ROOT}\">"
    echo "    Options -Indexes +FollowSymLinks"
    echo "    AllowOverride All"
    printf '%s\n' "$access"
    echo "    LimitRequestBody ${max_upload}"
    echo "    <IfModule mod_headers.c>"
    echo "        Header always set X-Content-Type-Options \"nosniff\""
    echo "        Header always set X-Frame-Options \"DENY\""
    echo "        Header always set Referrer-Policy \"no-referrer\""
    echo "        Header always set Cache-Control \"no-store\""
    echo "    </IfModule>"
    echo "    <FilesMatch \"(?i)\\.(md|sql|bak|old|orig|save|swp|dist|example|inc|ini|conf|log|yml|yaml|json|lock|sh|env)$\">"
    echo "        Require all denied"
    echo "    </FilesMatch>"
    echo "</Directory>"
    echo
    echo "<Directory \"${APP_ROOT}\">"
    echo "    Require all denied"
    echo "</Directory>"
    echo
    echo "<Directory \"${CONFIG_ROOT}\">"
    echo "    Require all denied"
    echo "</Directory>"
    echo
    echo "<Directory \"${RUNTIME_ROOT}\">"
    echo "    Require all denied"
    echo "</Directory>"
    echo
    echo "<Directory \"${LOG_ROOT}\">"
    echo "    Require all denied"
    echo "</Directory>"
    echo
    echo "<Directory \"${BACKUP_ROOT}\">"
    echo "    Require all denied"
    echo "</Directory>"
    if [[ "$require_https" == "1" ]] && https_available; then
      echo
      echo "<IfModule mod_rewrite.c>"
      echo "    RewriteEngine On"
      echo "    RewriteCond %{HTTPS} !=on"
      echo "    RewriteCond %{REQUEST_URI} ^${PUBLIC_URL_PATH}(/|$)"
      echo "    RewriteRule ^ https://%{HTTP_HOST}%{REQUEST_URI} [R=301,L]"
      echo "</IfModule>"
    fi
  } >"$APACHE_CONF"
  if [[ -d /etc/apache2/conf-available ]] && command -v a2enconf >/dev/null 2>&1; then
    a2enconf automasapi >/dev/null 2>&1 || true
  fi
}

apache_reload() {
  if command -v apachectl >/dev/null 2>&1; then
    apachectl configtest >/dev/null || die "Apache configtest failed"
  elif [[ -n "$APACHE_BIN" ]]; then
    "$APACHE_BIN" -t >/dev/null || die "Apache configtest failed"
  fi
  if command -v systemctl >/dev/null 2>&1; then
    if systemctl reload "$APACHE_SERVICE" >/dev/null 2>&1; then
      return 0
    fi
    if systemctl reload httpd >/dev/null 2>&1; then
      return 0
    fi
    if systemctl reload apache2 >/dev/null 2>&1; then
      return 0
    fi
    die "Apache reload failed"
  fi
  if command -v apachectl >/dev/null 2>&1; then
    apachectl graceful >/dev/null || die "Apache reload failed"
    return 0
  fi
  die "Unable to reload Apache"
}

is_activated() {
  [[ -f "${STATE_DIR}/steps/activated" || -f "${STATE_DIR}/activation.approved" ]]
}

is_release_extract() {
  local path="$1"
  [[ -n "$path" && -d "$path" ]] || return 1
  [[ -d "${path}/.git" ]] && return 1
  [[ -f "${path}/install.sh" && -f "${path}/install-lib.sh" && -f "${path}/VERSION" ]]
}

cleanup_protected_path() {
  local path="$1"
  case "$path" in
    ""|/|/root|/usr|/var|/opt|/etc|/var/www|/var/www/html|"$APP_ROOT"|"$PUBLIC_ROOT"|"$CONFIG_ROOT"|"$RUNTIME_ROOT"|"$LOG_ROOT"|"$BACKUP_ROOT"|"$STATE_DIR"|"$SHARE_ROOT")
      return 0
      ;;
  esac
  return 1
}

cleanup_installer_artifacts() {
  local pkg="${1:-}"
  # Never delete a development repository.
  if [[ -n "$pkg" && -d "${pkg}/.git" ]]; then
    return 0
  fi
  local marker="${STATE_DIR}/package_source"
  local recorded=""
  [[ -f "$marker" ]] && recorded="$(tr -d '[:space:]' <"$marker")"

  cleanup_one() {
    local path="$1"
    [[ -n "$path" && -e "$path" ]] || return 0
    cleanup_protected_path "$path" && return 0
    [[ -d "${path}/.git" ]] && return 0
    if [[ -d "$path" ]] && is_release_extract "$path"; then
      rm -rf "$path"
      return 0
    fi
    case "$path" in
      /var/lib/automasapi/automasapi-*|/tmp/automasapi-*|/tmp/automasapi.*|/var/tmp/automasapi-*|/root/automasapi-release|/root/automasapi-release/*|/root/automasapi-v*)
        rm -rf "$path"
        ;;
    esac
  }

  cleanup_release_dir() {
    local dir="$1"
    [[ -d "$dir" ]] || return 0
    find "$dir" -maxdepth 1 \( -name 'automasapi-v*.tar.gz' -o -name 'automasapi-v*.tar.gz.sha256' -o -name 'automasapi-v*.tar.gz.asc' -o -name 'automasapi-v*-INSTALL.txt' -o -name 'automasapi-v*-RELEASE_INFO.txt' -o -name 'automasapi-v*-checksums.sha256' \) -exec rm -f {} \;
    find "$dir" -mindepth 1 -maxdepth 1 -type d -name 'automasapi-v*' ! -exec test -d '{}/.git' \; -exec rm -rf {} \;
  }

  cleanup_one "$recorded"
  cleanup_one "$pkg"
  cleanup_one "/tmp/automasapi-stage"
  cleanup_release_dir /root
  cleanup_release_dir /root/automasapi-release
  cleanup_release_dir /tmp
  cleanup_release_dir /var/tmp
  if [[ -n "$pkg" ]]; then
    cleanup_release_dir "$(dirname "$pkg")"
  fi
  if [[ -d "$SHARE_ROOT" ]]; then
    find "$SHARE_ROOT" -maxdepth 1 \( -name 'automasapi-v*.tar.gz' -o -name '*.tar.gz' -o -name '*.bak' -o -name '*.old' \) -exec rm -f {} \;
  fi
}

php_file_ok() {
  local path="$1"
  [[ -f "$path" && ! -d "$path" ]] || return 1
  [[ -n "$PHP_BIN" ]] || PHP_BIN="$(command -v php || true)"
  [[ -n "$PHP_BIN" ]] || return 1
  "$PHP_BIN" -l "$path" >/dev/null 2>&1
}

http_status() {
  local url="$1"
  if command -v curl >/dev/null 2>&1; then
    curl -k -sS -o /dev/null -w '%{http_code}' --max-time 10 "$url" 2>/dev/null || true
    return 0
  fi
  if [[ -n "$PHP_BIN" ]]; then
    "$PHP_BIN" -r '
      $url = $argv[1];
      $ctx = stream_context_create(array(
        "http" => array("timeout" => 10, "ignore_errors" => true),
        "ssl" => array("verify_peer" => false, "verify_peer_name" => false)
      ));
      $body = @file_get_contents($url, false, $ctx);
      $code = 0;
      if (!empty($http_response_header[0]) && preg_match("/\\s(\\d{3})\\s/", $http_response_header[0], $m)) {
        $code = $m[1];
      }
      echo $code;
    ' "$url" 2>/dev/null || true
    return 0
  fi
  echo "000"
}

http_fetch_body() {
  local url="$1" body_file="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -k -sS -o "$body_file" -w '%{http_code}' --max-time 10 \
      -H 'Accept: application/json' "$url" 2>/dev/null || true
    return 0
  fi
  if [[ -n "${PHP_BIN:-}" ]] || PHP_BIN="$(command -v php || true)"; then
    "$PHP_BIN" -r '
      $url = $argv[1];
      $out = $argv[2];
      $ctx = stream_context_create(array(
        "http" => array(
          "timeout" => 10,
          "ignore_errors" => true,
          "header" => "Accept: application/json\r\n"
        ),
        "ssl" => array("verify_peer" => false, "verify_peer_name" => false)
      ));
      $body = @file_get_contents($url, false, $ctx);
      if ($body === false) { $body = ""; }
      file_put_contents($out, $body);
      $code = 0;
      if (!empty($http_response_header[0]) && preg_match("/\\s(\\d{3})\\s/", $http_response_header[0], $m)) {
        $code = $m[1];
      }
      echo $code;
    ' "$url" "$body_file" 2>/dev/null || true
    return 0
  fi
  echo "000"
}

api_php_route_ok() {
  local url="$1" body_file="$2" code
  : >"$body_file"
  code="$(http_fetch_body "$url" "$body_file")"
  case "$code" in
    200|401|403) ;;
    *) return 1 ;;
  esac
  grep -Eqi '<html|<!DOCTYPE html|assets/landing\.css' "$body_file" && return 1
  grep -Eq '"status"[[:space:]]*:' "$body_file" || return 1
  return 0
}

check_api_accessible() {
  local path="${PUBLIC_URL_PATH}"
  local url body_file
  body_file="$(mktemp)"
  for url in \
    "http://127.0.0.1${path}/authenticate" \
    "https://127.0.0.1${path}/authenticate" \
    "http://127.0.0.1${path}/index.php" \
    "https://127.0.0.1${path}/index.php"
  do
    if api_php_route_ok "$url" "$body_file"; then
      rm -f "$body_file"
      return 0
    fi
  done
  rm -f "$body_file"
  return 1
}

run_health_checks() {
  local fail=0
  local require_http="${1:-0}"
  check() {
    local label="$1" ok="$2"
    if [[ "$ok" == "1" ]]; then
      echo "PASS  ${label}"
    else
      echo "FAIL  ${label}"
      fail=1
    fi
  }
  check "bootstrap" "$([[ -f ${APP_ROOT}/bootstrap.php && ! -d ${APP_ROOT}/bootstrap.php ]] && echo 1 || echo 0)"
  check "public index" "$([[ -f ${PUBLIC_ROOT}/index.php && ! -d ${PUBLIC_ROOT}/index.php ]] && echo 1 || echo 0)"
  check "public path" "$([[ -d ${PUBLIC_ROOT} ]] && echo 1 || echo 0)"
  check "config" "$([[ -f ${CONFIG_ROOT}/automasapi.conf ]] && echo 1 || echo 0)"
  check "share version" "$([[ -f ${SHARE_ROOT}/VERSION ]] && echo 1 || echo 0)"
  check "share manifest" "$([[ -f ${SHARE_ROOT}/manifest.json ]] && echo 1 || echo 0)"
  if [[ -f "${CONFIG_ROOT}/automasapi.conf" ]]; then
    local mode
    mode="$(stat -c '%a' "${CONFIG_ROOT}/automasapi.conf" 2>/dev/null || stat -f '%OLp' "${CONFIG_ROOT}/automasapi.conf" 2>/dev/null || echo '')"
    if [[ "$mode" == "640" || "$mode" == "600" || "$mode" == "0640" || "$mode" == "0600" ]]; then
      check "config permissions" 1
    else
      check "config permissions" 0
    fi
  fi
  if [[ -d /etc/logrotate.d ]]; then
    check "logrotate" "$([[ -f /etc/logrotate.d/automasapi ]] && echo 1 || echo 0)"
  else
    echo "INFO  logrotate.d not present"
  fi
  if [[ -f /etc/fail2ban/jail.d/automasapi.local ]]; then
    check "fail2ban jail" 1
  else
    echo "INFO  fail2ban jail not installed"
  fi
  if [[ -f "${STATE_DIR}/firewall.backend" ]]; then
    echo "INFO  firewall backend $(tr -d '[:space:]' <"${STATE_DIR}/firewall.backend")"
  fi
  if config_has_live_placeholders "${CONFIG_ROOT}/automasapi.conf"; then
    check "placeholders cleared" 0
  else
    check "placeholders cleared" 1
  fi
  if php_file_ok "${APP_ROOT}/bootstrap.php"; then
    check "bootstrap syntax" 1
  else
    check "bootstrap syntax" 0
  fi
  if php_file_ok "${PUBLIC_ROOT}/index.php"; then
    check "public php syntax" 1
  else
    check "public php syntax" 0
  fi
  if command -v apachectl >/dev/null 2>&1 && apachectl configtest >/dev/null 2>&1; then
    check "apache config" 1
  elif [[ -n "$APACHE_BIN" ]] && "$APACHE_BIN" -t >/dev/null 2>&1; then
    check "apache config" 1
  else
    check "apache config" 0
  fi
  if [[ "$require_http" == "1" ]]; then
    if check_api_accessible; then
      check "api accessibility" 1
    else
      check "api accessibility" 0
    fi
  fi
  if is_activated; then
    check "activation" 1
  else
    echo "INFO  activation pending"
  fi
  if [[ -f /var/www/html/.htaccess ]] && grep -Fq '# BEGIN AUTOMAS WEBROOT SECURITY' /var/www/html/.htaccess; then
    check "webroot htaccess" 1
  elif is_activated || [[ "$require_http" == "1" ]]; then
    check "webroot htaccess" 0
  else
    echo "INFO  webroot htaccess pending"
  fi
  if [[ -n "${APACHE_CONF_DIR:-}" && -f "${APACHE_CONF_DIR}/zz-automasapi-webroot.conf" ]]; then
    check "webroot apache rules" 1
  elif is_activated || [[ "$require_http" == "1" ]]; then
    check "webroot apache rules" 0
  else
    echo "INFO  webroot apache rules pending"
  fi
  echo "URL   https://<PBX_DOMAIN>${PUBLIC_URL_PATH}"
  return "$fail"
}

conf_first_value() {
  local file="$1" key="$2"
  [[ -f "$file" ]] || return 0
  awk -F= -v k="$key" '
    BEGIN { IGNORECASE=1 }
    $0 ~ "^[[:space:]]*" k "[[:space:]]*=" {
      sub(/^[^=]*=/, "", $0)
      gsub(/\r/, "", $0)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", $0)
      print $0
      exit
    }
  ' "$file"
}

detect_ssh_port() {
  local port
  port="$(conf_first_value /etc/ssh/sshd_config Port)"
  [[ "$port" =~ ^[0-9]+$ ]] || port=22
  printf '%s\n' "$port"
}

detect_http_ports() {
  local ports="" f
  for f in /etc/httpd/conf/httpd.conf /etc/httpd/conf.d/*.conf /etc/apache2/ports.conf /etc/apache2/sites-enabled/*; do
    [[ -f "$f" ]] || continue
    ports="${ports} $(awk 'BEGIN{IGNORECASE=1} $1=="Listen" {print $2}' "$f" | sed 's/.*://')"
  done
  ports="$(printf '%s\n' $ports | awk 'NF && $1 ~ /^[0-9]+$/ {print $1}' | sort -n | uniq)"
  if [[ -z "$ports" ]]; then
    ports="80"
    https_available && ports="${ports}"$'\n'"443"
  fi
  printf '%s\n' "$ports"
}

detect_asterisk_ports() {
  local ami sip iax rtpstart rtpend httpbind httptls
  ami="$(conf_first_value /etc/asterisk/manager.conf port)"
  [[ -z "$ami" ]] && ami="$(conf_first_value /etc/asterisk/manager.conf bindport)"
  [[ "$ami" =~ ^[0-9]+$ ]] || ami=5038

  sip="$(conf_first_value /etc/asterisk/sip.conf bindport)"
  [[ "$sip" =~ ^[0-9]+$ ]] || sip=5060

  iax="$(conf_first_value /etc/asterisk/iax.conf bindport)"
  [[ "$iax" =~ ^[0-9]+$ ]] || iax=4569

  rtpstart="$(conf_first_value /etc/asterisk/rtp.conf rtpstart)"
  rtpend="$(conf_first_value /etc/asterisk/rtp.conf rtpend)"
  [[ "$rtpstart" =~ ^[0-9]+$ ]] || rtpstart=10000
  [[ "$rtpend" =~ ^[0-9]+$ ]] || rtpend=20000

  httpbind="$(conf_first_value /etc/asterisk/http.conf bindport)"
  httptls="$(conf_first_value /etc/asterisk/http.conf tlsbindport)"

  printf 'ami=%s\n' "$ami"
  printf 'sip=%s\n' "$sip"
  printf 'iax=%s\n' "$iax"
  printf 'rtp=%s:%s\n' "$rtpstart" "$rtpend"
  [[ "$httpbind" =~ ^[0-9]+$ ]] && printf 'webrtc_http=%s\n' "$httpbind"
  [[ "$httptls" =~ ^[0-9]+$ ]] && printf 'webrtc_https=%s\n' "$httptls"

  if [[ -f /etc/asterisk/pjsip.conf ]]; then
    awk 'BEGIN{IGNORECASE=1} $1=="bind" {print $3}' /etc/asterisk/pjsip.conf \
      | sed 's/.*://' | awk 'NF && $1 ~ /^[0-9]+$/ {print "pjsip="$1}' | sort -u
  fi
}

detect_firewall_backend() {
  if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    echo firewalld
    return 0
  fi
  if command -v nft >/dev/null 2>&1 && nft list ruleset >/dev/null 2>&1; then
    if nft list ruleset 2>/dev/null | grep -q 'table '; then
      echo nftables
      return 0
    fi
  fi
  if command -v iptables >/dev/null 2>&1 && iptables -S >/dev/null 2>&1; then
    echo iptables
    return 0
  fi
  echo none
}

port_is_listening() {
  local proto="$1" port="$2"
  command -v ss >/dev/null 2>&1 || return 1
  if [[ "$proto" == udp ]]; then
    ss -lnu 2>/dev/null | grep -Eq "[:.]${port}[[:space:]]"
  else
    ss -lnt 2>/dev/null | grep -Eq "[:.]${port}[[:space:]]"
  fi
}

record_service_inventory() {
  mkdir -p "$STATE_DIR"
  {
    echo "ssh=$(detect_ssh_ports 2>/dev/null | tr '\n' ',' | sed 's/,$//' || detect_ssh_port)"
    echo "http=$(detect_http_ports | tr '\n' ',' | sed 's/,$//')"
    detect_asterisk_ports
    echo "backend=$(detect_firewall_backend)"
    port_is_listening tcp 3306 && echo "mariadb=3306"
    port_is_listening tcp 8088 && echo "ari_http=8088"
    port_is_listening tcp 8089 && echo "ari_https=8089"
    port_is_listening tcp 4445 && echo "fop2=4445"
    port_is_listening udp 69 && echo "tftp=69"
    if [[ -f /etc/asterisk/manager.conf ]]; then
      echo "ami_bind=$(conf_first_value /etc/asterisk/manager.conf bindaddr)"
    fi
  } >"${STATE_DIR}/service-ports"
  detect_firewall_backend >"${STATE_DIR}/firewall.backend"
  chmod 0600 "${STATE_DIR}/service-ports" "${STATE_DIR}/firewall.backend"
}

firewalld_ensure_port() {
  local spec="$1"
  firewall-cmd --query-port="$spec" >/dev/null 2>&1 && return 0
  firewall-cmd --permanent --add-port="$spec" >/dev/null
  firewall-cmd --add-port="$spec" >/dev/null
}

iptables_ensure_accept() {
  local proto="$1" port="$2"
  iptables -C INPUT -p "$proto" --dport "$port" -j ACCEPT >/dev/null 2>&1 && return 0
  iptables -I INPUT -p "$proto" --dport "$port" -j ACCEPT
}

nft_ensure_accept() {
  local proto="$1" port="$2"
  nft list ruleset 2>/dev/null | grep -Eq "dport ${port} .*accept|${proto} dport ${port} accept" && return 0
  if nft list chain inet filter input >/dev/null 2>&1; then
    nft add rule inet filter input "$proto" dport "$port" accept
  elif nft list chain ip filter INPUT >/dev/null 2>&1; then
    nft add rule ip filter INPUT "$proto" dport "$port" accept
  fi
}

ensure_port_allowed() {
  local backend="$1" proto="$2" port="$3"
  case "$backend" in
    firewalld) firewalld_ensure_port "${port}/${proto}" ;;
    iptables) iptables_ensure_accept "$proto" "$port" ;;
    nftables) nft_ensure_accept "$proto" "$port" ;;
  esac
}

ensure_rtp_allowed() {
  local backend="$1" start="$2" end="$3"
  case "$backend" in
    firewalld) firewalld_ensure_port "${start}-${end}/udp" ;;
    iptables)
      iptables -C INPUT -p udp --dport "${start}:${end}" -j ACCEPT >/dev/null 2>&1 \
        || iptables -I INPUT -p udp --dport "${start}:${end}" -j ACCEPT
      ;;
    nftables)
      nft list ruleset 2>/dev/null | grep -q "${start}-${end}" && return 0
      if nft list chain inet filter input >/dev/null 2>&1; then
        nft add rule inet filter input udp dport "${start}-${end}" accept
      elif nft list chain ip filter INPUT >/dev/null 2>&1; then
        nft add rule ip filter INPUT udp dport "${start}-${end}" accept
      fi
      ;;
  esac
}

apply_firewall_hardening() {
  local approve="${1:-0}"
  local backend ssh_port http_port ami sip iax rtp webrtc pjsip
  record_service_inventory
  backend="$(detect_firewall_backend)"
  log "Detected firewall backend: ${backend}"
  log "Detected service ports: $(tr '\n' ' ' <"${STATE_DIR}/service-ports")"

  ssh_port="$(detect_ssh_port)"
  ami=""
  sip=""
  iax=""
  rtp=""

  if [[ "$backend" == "none" ]]; then
    if [[ "$approve" != "1" && ! -f "${STATE_DIR}/firewall.approved" ]]; then
      log "No active firewall detected; leaving host firewall state unchanged"
      log "Disruptive firewall enablement skipped. Approve with: touch ${STATE_DIR}/firewall.approved"
      return 0
    fi
    if command -v firewall-cmd >/dev/null 2>&1; then
      log "Operator approved enabling firewalld with detected service ports preserved"
      systemctl enable firewalld >/dev/null 2>&1 || true
      systemctl start firewalld >/dev/null 2>&1 || true
      backend="firewalld"
    else
      log "No firewall backend available to enable"
      return 0
    fi
  fi

  ami="$(awk -F= '$1=="ami"{print $2}' "${STATE_DIR}/service-ports")"
  sip="$(awk -F= '$1=="sip"{print $2}' "${STATE_DIR}/service-ports")"
  iax="$(awk -F= '$1=="iax"{print $2}' "${STATE_DIR}/service-ports")"
  rtp="$(awk -F= '$1=="rtp"{print $2}' "${STATE_DIR}/service-ports")"

  # Additive allow rules only for services already listening.
  # Never flush, never change default policy, never open AMI/DB/FOP2/TFTP.
  for http_port in $(detect_http_ports); do
    port_is_listening tcp "$http_port" || continue
    ensure_port_allowed "$backend" tcp "$http_port" || true
  done
  if port_is_listening tcp "$ssh_port"; then
    ensure_port_allowed "$backend" tcp "$ssh_port" || true
  fi
  if [[ -n "$sip" ]] && { port_is_listening udp "$sip" || port_is_listening tcp "$sip"; }; then
    port_is_listening udp "$sip" && ensure_port_allowed "$backend" udp "$sip" || true
    port_is_listening tcp "$sip" && ensure_port_allowed "$backend" tcp "$sip" || true
  fi
  if [[ -n "$iax" ]] && port_is_listening udp "$iax"; then
    ensure_port_allowed "$backend" udp "$iax" || true
  fi
  # AMI, MariaDB, FOP2 and TFTP stay closed unless an operator already allowed them.
  if [[ "$rtp" == *:* ]] && { pgrep -x asterisk >/dev/null 2>&1 || pidof asterisk >/dev/null 2>&1; }; then
    ensure_rtp_allowed "$backend" "${rtp%%:*}" "${rtp##*:}" || true
  fi
  while IFS= read -r webrtc; do
    [[ "$webrtc" == webrtc_http=* || "$webrtc" == webrtc_https=* ]] || continue
    port_is_listening tcp "${webrtc#*=}" || continue
    ensure_port_allowed "$backend" tcp "${webrtc#*=}" || true
  done <"${STATE_DIR}/service-ports"
  while IFS= read -r pjsip; do
    [[ "$pjsip" == pjsip=* ]] || continue
    port_is_listening udp "${pjsip#*=}" && ensure_port_allowed "$backend" udp "${pjsip#*=}" || true
    port_is_listening tcp "${pjsip#*=}" && ensure_port_allowed "$backend" tcp "${pjsip#*=}" || true
  done <"${STATE_DIR}/service-ports"

  if [[ "$backend" == "firewalld" ]]; then
    firewall-cmd --reload >/dev/null 2>&1 || true
  fi
  log "Additive firewall allows applied for detected SSH/HTTP/HTTPS/SIP/RTP/WebRTC ports"
  if command -v ss >/dev/null 2>&1 && ss -lnt 2>/dev/null | grep -Eq '[:.]5038[[:space:]]'; then
    log "AMI port 5038 remains a local administrative service and is not opened by the installer"
  fi
}

install_fail2ban_if_needed() {
  if command -v fail2ban-client >/dev/null 2>&1 || [[ -d /etc/fail2ban ]]; then
    return 0
  fi
  [[ -n "$PKG_MGR" ]] || return 0
  log "Installing fail2ban for API authentication protection"
  if [[ "$PKG_MGR" == "apt-get" ]]; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y fail2ban || log "WARNING: fail2ban package install failed"
  else
    "$PKG_MGR" install -y fail2ban || log "WARNING: fail2ban package install failed"
  fi
}

configure_fail2ban() {
  local pkg="${1:-}"
  local filter_src jail_src
  install_fail2ban_if_needed
  [[ -d /etc/fail2ban ]] || { log "Fail2ban not available; skipping jail configuration"; return 0; }

  filter_src="${pkg}/config/fail2ban/filter.d/automasapi.conf"
  jail_src="${pkg}/config/fail2ban/jail.d/automasapi.local"
  [[ -f "$filter_src" ]] || filter_src="${SHARE_ROOT}/config/fail2ban/filter.d/automasapi.conf"
  [[ -f "$jail_src" ]] || jail_src="${SHARE_ROOT}/config/fail2ban/jail.d/automasapi.local"
  [[ -f "$filter_src" && -f "$jail_src" ]] || { log "WARNING: Fail2ban templates missing"; return 0; }

  mkdir -p /etc/fail2ban/filter.d /etc/fail2ban/jail.d
  cp -a "$filter_src" /etc/fail2ban/filter.d/automasapi.conf
  # Preserve an existing Automas jail if an operator customized it.
  if [[ ! -f /etc/fail2ban/jail.d/automasapi.local ]]; then
    cp -a "$jail_src" /etc/fail2ban/jail.d/automasapi.local
  fi
  sed -i "s#^logpath[[:space:]]*=.*#logpath  = ${LOG_ROOT}/security.log#" /etc/fail2ban/jail.d/automasapi.local
  local jail=/etc/fail2ban/jail.d/automasapi.local action="" ports
  # Scope stock API bans to HTTP(S). Leave a customized action unchanged.
  if grep -Eq '^action[[:space:]]*=[[:space:]]*(%\(action_\)s|[a-z0-9-]+-multiport\[name=automasapi,.*)[[:space:]]*$' "$jail"; then
    case "$(detect_firewall_backend)" in
      firewalld) action=firewallcmd-multiport ;;
      iptables) action=iptables-multiport ;;
      nftables) action=nftables-multiport ;;
    esac
    ports="$(detect_http_ports | grep -E '^[0-9]+$' | paste -sd, -)" || ports=""
    if [[ -n "$action" && -f "/etc/fail2ban/action.d/${action}.conf" && -n "$ports" ]]; then
      sed -i -E "s|^action[[:space:]]*=.*|action = ${action}[name=automasapi, port=\"${ports}\", protocol=tcp]|" "$jail"
    else
      log "WARNING: HTTP-only Fail2ban action unavailable; keeping the existing API jail action"
    fi
  else
    log "Existing customized Fail2ban action preserved; verify that it bans HTTP(S) only"
  fi

  if command -v fail2ban-client >/dev/null 2>&1; then
    if fail2ban-client ping >/dev/null 2>&1; then
      fail2ban-client reload >/dev/null 2>&1 || true
    elif command -v systemctl >/dev/null 2>&1; then
      systemctl enable fail2ban >/dev/null 2>&1 || true
      systemctl start fail2ban >/dev/null 2>&1 || true
    fi
  fi
  # Keep existing service jails enabled when their stock configs are already present.
  local jail_name
  for jail_name in sshd asterisk asterisk-ami; do
    if [[ -f "/etc/fail2ban/jail.d/${jail_name}.conf" || -f "/etc/fail2ban/jail.d/${jail_name}.local" ]] \
      || grep -Eq "^\[${jail_name}\]" /etc/fail2ban/jail.local /etc/fail2ban/jail.conf 2>/dev/null; then
      if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client ping >/dev/null 2>&1; then
        fail2ban-client status "$jail_name" >/dev/null 2>&1 || log "WARNING: Fail2ban jail ${jail_name} is present but not active"
      fi
    fi
  done
  log "Fail2ban jail automasapi configured; existing jails preserved"
}

configure_logrotate() {
  local pkg="${1:-}"
  local src="${pkg}/config/logrotate-automasapi"
  [[ -f "$src" ]] || src="${SHARE_ROOT}/config/logrotate-automasapi"
  [[ -d /etc/logrotate.d ]] || return 0
  {
    echo "${LOG_ROOT}/*.log {"
    echo "    weekly"
    echo "    rotate 8"
    echo "    missingok"
    echo "    notifempty"
    echo "    compress"
    echo "    delaycompress"
    echo "    copytruncate"
    echo "    create 0640 root ${WEB_GROUP}"
    echo "}"
  } >/etc/logrotate.d/automasapi
  chmod 0644 /etc/logrotate.d/automasapi
}

prepare_private_state() {
  local path file
  for path in "$RUNTIME_ROOT" "$STATE_DIR" "$BACKUP_ROOT" "$LOG_ROOT" "$SHARE_ROOT" "$CONFIG_ROOT" "$APP_ROOT" "$QUARANTINE_ROOT"; do
    [[ ! -L "$path" && ( ! -e "$path" || -d "$path" ) ]] || die "Unsafe installer path: $path"
  done
  mkdir -p "$RUNTIME_ROOT" "$STATE_DIR" "$BACKUP_ROOT" "$LOG_ROOT" "$QUARANTINE_ROOT" "$RUNTIME_ROOT/ratelimit"
  chown root:"$WEB_GROUP" "$RUNTIME_ROOT" "$LOG_ROOT"
  chmod 0750 "$RUNTIME_ROOT" "$LOG_ROOT"
  chown root:root "$STATE_DIR" "$BACKUP_ROOT" "$QUARANTINE_ROOT"
  chmod 0700 "$STATE_DIR" "$BACKUP_ROOT" "$QUARANTINE_ROOT"
  chown "$WEB_USER:$WEB_GROUP" "$RUNTIME_ROOT/ratelimit"
  chmod 0750 "$RUNTIME_ROOT/ratelimit"
  for file in "$LOG_ROOT/"*.log; do
    [[ -e "$file" || -L "$file" ]] || continue
    [[ -f "$file" && ! -L "$file" ]] || die "Unsafe log file: $file"
    if [[ "$file" == "$LOG_ROOT/security.log" ]]; then
      chown "$WEB_USER:$WEB_GROUP" "$file"
    else
      chown root:"$WEB_GROUP" "$file"
    fi
    chmod 0640 "$file"
  done
  if [[ ! -e "$LOG_ROOT/security.log" ]]; then
    install -m 0640 -o "$WEB_USER" -g "$WEB_GROUP" /dev/null "$LOG_ROOT/security.log"
  fi
}

protect_credential_files() {
  local file
  for file in /etc/issabel.conf /etc/amportal.conf "${CONFIG_ROOT}/automasapi.conf" "${CONFIG_ROOT}/theme.conf"; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    chmod o-rwx "$file" 2>/dev/null || true
  done
  if [[ -f "${CONFIG_ROOT}/automasapi.conf" ]]; then
    chown root:"$WEB_GROUP" "${CONFIG_ROOT}/automasapi.conf"
    chmod 0640 "${CONFIG_ROOT}/automasapi.conf"
  fi
}

protect_runtime_state() {
  prepare_private_state
  mkdir -p "$STATE_DIR" "$BACKUP_ROOT" "$RUNTIME_ROOT/ratelimit" "$LOG_ROOT"
  chown root:root "$STATE_DIR" "$BACKUP_ROOT"
  chmod 0700 "$STATE_DIR" "$BACKUP_ROOT"
  chown root:"$WEB_GROUP" "$RUNTIME_ROOT" "$LOG_ROOT"
  chown "$WEB_USER:$WEB_GROUP" "$RUNTIME_ROOT/ratelimit"
  chmod 0750 "$RUNTIME_ROOT" "$RUNTIME_ROOT/ratelimit" "$LOG_ROOT"
  protect_credential_files
  if [[ -f "${LOG_ROOT}/security.log" ]]; then
    chown "$WEB_USER:$WEB_GROUP" "${LOG_ROOT}/security.log"
    chmod 0640 "${LOG_ROOT}/security.log"
  fi
}

apply_security_hardening() {
  local pkg="${1:-}"
  local apply_fw="${2:-0}"
  protect_runtime_state
  configure_logrotate "$pkg"
  configure_fail2ban "$pkg"
  apply_firewall_hardening "$apply_fw"
}

remove_security_hardening() {
  rm -f /etc/fail2ban/jail.d/automasapi.local /etc/fail2ban/filter.d/automasapi.conf
  rm -f /etc/logrotate.d/automasapi
  if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now automasapi-security.timer >/dev/null 2>&1 || true
  fi
  rm -f /etc/systemd/system/automasapi-security.service /etc/systemd/system/automasapi-security.timer
  if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client ping >/dev/null 2>&1; then
    fail2ban-client reload >/dev/null 2>&1 || true
  fi
}

php_validate_ip() {
  local value="$1"
  [[ -n "$PHP_BIN" ]] || PHP_BIN="$(command -v php || true)"
  [[ -n "$PHP_BIN" ]] || return 1
  "$PHP_BIN" -r 'exit(filter_var($argv[1], FILTER_VALIDATE_IP) ? 0 : 1);' "$value"
}

normalize_ip_entry() {
  local raw="$1"
  raw="$(printf '%s' "$raw" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [[ -n "$raw" ]] || return 1
  [[ -n "$PHP_BIN" ]] || PHP_BIN="$(command -v php || true)"
  [[ -n "$PHP_BIN" ]] || return 1
  "$PHP_BIN" -r '
    $raw = $argv[1];
    if (strpos($raw, "/") !== false) {
      $parts = explode("/", $raw, 2);
      if (count($parts) !== 2 || !ctype_digit($parts[1])) exit(1);
      $bin = @inet_pton($parts[0]);
      if ($bin === false) exit(1);
      $mask = intval($parts[1]);
      $max = strlen($bin) * 8;
      if ($mask < 0 || $mask > $max) exit(1);
      echo inet_ntop($bin) . "/" . $mask;
      exit(0);
    }
    $bin = @inet_pton($raw);
    if ($bin === false) exit(1);
    echo inet_ntop($bin);
  ' "$raw"
}

ip_filter_enabled() {
  local flag ips
  flag="$(read_config_value automasapi_ip_filter | tr 'A-Z' 'a-z')"
  ips="$(read_config_value automasapi_allowed_ips)"
  if [[ -z "$flag" ]]; then
    [[ -n "$ips" ]]
    return
  fi
  [[ "$flag" == "enabled" || "$flag" == "1" || "$flag" == "true" || "$flag" == "yes" ]]
}

trusted_ip_list() {
  local ips entry normalized
  ips="$(read_config_value automasapi_allowed_ips)"
  [[ -n "$ips" ]] || return 0
  local IFS=','
  for entry in $ips; do
    normalized="$(normalize_ip_entry "$entry" || true)"
    [[ -n "$normalized" ]] && printf '%s\n' "$normalized"
  done
}

trusted_ip_contains() {
  local needle="$1" item
  while IFS= read -r item; do
    [[ "$item" == "$needle" ]] && return 0
  done < <(trusted_ip_list)
  return 1
}

join_trusted_ips() {
  local first=1 item
  while IFS= read -r item; do
    [[ -n "$item" ]] || continue
    if [[ "$first" -eq 1 ]]; then
      printf '%s' "$item"
      first=0
    else
      printf ',%s' "$item"
    fi
  done
}

operator_source_ip() {
  if [[ -n "${SSH_CLIENT:-}" ]]; then
    printf '%s\n' "${SSH_CLIENT%% *}"
    return 0
  fi
  if [[ -n "${SSH_CONNECTION:-}" ]]; then
    printf '%s\n' "${SSH_CONNECTION%% *}"
    return 0
  fi
  return 1
}

ip_entry_covers() {
  local ip="$1" entry="$2"
  [[ -n "$PHP_BIN" ]] || PHP_BIN="$(command -v php || true)"
  [[ -n "$PHP_BIN" ]] || return 1
  "$PHP_BIN" -r '
    $ip = $argv[1]; $entry = $argv[2];
    if ($ip === $entry) { exit(0); }
    $a = @inet_pton($ip); $b = false;
    if (strpos($entry, "/") === false) {
      $b = @inet_pton($entry);
      exit(($a !== false && $b !== false && $a === $b) ? 0 : 1);
    }
    list($subnet, $mask) = explode("/", $entry, 2);
    $ipBin = @inet_pton($ip); $subBin = @inet_pton($subnet);
    if ($ipBin === false || $subBin === false || strlen($ipBin) !== strlen($subBin) || !ctype_digit($mask)) exit(1);
    $mask = intval($mask); $max = strlen($ipBin) * 8;
    if ($mask < 0 || $mask > $max) exit(1);
    $bytes = intdiv($mask, 8); $bits = $mask % 8;
    if ($bytes > 0 && substr($ipBin, 0, $bytes) !== substr($subBin, 0, $bytes)) exit(1);
    if ($bits === 0) exit(0);
    $maskByte = (0xFF << (8 - $bits)) & 0xFF;
    exit(((ord($ipBin[$bytes]) & $maskByte) === (ord($subBin[$bytes]) & $maskByte)) ? 0 : 1);
  ' "$ip" "$entry"
}

list_covers_ip() {
  local ip="$1" entry
  [[ "$ip" == "127.0.0.1" || "$ip" == "::1" ]] && return 0
  while IFS= read -r entry; do
    ip_entry_covers "$ip" "$entry" && return 0
  done < <(trusted_ip_list)
  return 1
}

assert_no_operator_lockout() {
  local op
  ip_filter_enabled || return 0
  op="$(operator_source_ip || true)"
  [[ -n "$op" ]] || return 0
  if ! list_covers_ip "$op"; then
    die "Refusing change that would lock out the current operator address ${op}. Add that address first or disable the IP filter."
  fi
}

apply_api_access_rules() {
  detect_runtime
  resolve_public_name ""
  [[ -n "$APACHE_CONF_DIR" ]] || die "Apache configuration directory not found"
  if is_activated; then
    write_apache_conf 0
  else
    write_apache_conf 1
  fi
  apache_reload
}

write_trusted_ip_list() {
  local joined="$1"
  set_config_key "automasapi_allowed_ips" "$joined"
}

trusted_ip_add() {
  local raw normalized current
  local added=0
  [[ $# -gt 0 ]] || die "Provide at least one IPv4/IPv6 address or CIDR"
  current="$(trusted_ip_list)"
  for raw in "$@"; do
    normalized="$(normalize_ip_entry "$raw")" || die "Invalid address or CIDR: ${raw}"
    if printf '%s\n' "$current" | grep -Fxq "$normalized"; then
      echo "Already present: ${normalized}"
      continue
    fi
    if [[ -n "$current" ]]; then
      current="${current}"$'\n'"${normalized}"
    else
      current="$normalized"
    fi
    echo "Added: ${normalized}"
    added=1
  done
  write_trusted_ip_list "$(printf '%s\n' "$current" | join_trusted_ips)"
  apply_api_access_rules
  [[ "$added" -eq 1 ]] || true
}

proposed_list_covers_ip() {
  local ip="$1" entry
  shift
  [[ "$ip" == "127.0.0.1" || "$ip" == "::1" ]] && return 0
  for entry in "$@"; do
    ip_entry_covers "$ip" "$entry" && return 0
  done
  return 1
}

trusted_ip_remove() {
  local raw normalized current remaining="" op
  local remaining_items=()
  [[ $# -gt 0 ]] || die "Provide at least one IPv4/IPv6 address or CIDR"
  current="$(trusted_ip_list)"
  for raw in "$@"; do
    normalized="$(normalize_ip_entry "$raw")" || die "Invalid address or CIDR: ${raw}"
    if ! printf '%s\n' "$current" | grep -Fxq "$normalized"; then
      die "Address not in trusted list: ${normalized}"
    fi
    current="$(printf '%s\n' "$current" | grep -Fxv "$normalized" || true)"
    echo "Removed: ${normalized}"
  done
  remaining="$(printf '%s\n' "$current" | sed '/^$/d')"
  if ip_filter_enabled && [[ -z "$remaining" ]]; then
    die "Refusing to remove the last trusted address while the IP filter is enabled"
  fi
  if ip_filter_enabled; then
    op="$(operator_source_ip || true)"
    if [[ -n "$op" ]]; then
      mapfile -t remaining_items < <(printf '%s\n' "$remaining")
      if ! proposed_list_covers_ip "$op" "${remaining_items[@]:-}"; then
        die "Refusing change that would lock out the current operator address ${op}"
      fi
    fi
  fi
  write_trusted_ip_list "$(printf '%s\n' "$remaining" | join_trusted_ips)"
  apply_api_access_rules
}

trusted_ip_enable() {
  local ips op
  ips="$(trusted_ip_list)"
  [[ -n "$ips" ]] || die "Add at least one trusted IP before enabling the filter"
  op="$(operator_source_ip || true)"
  if [[ -n "$op" ]] && ! list_covers_ip "$op"; then
    die "Refusing to enable the IP filter because the current operator address ${op} is not trusted"
  fi
  set_config_key "automasapi_ip_filter" "enabled"
  apply_api_access_rules
  echo "Trusted IP filter enabled"
}

trusted_ip_disable() {
  set_config_key "automasapi_ip_filter" "disabled"
  apply_api_access_rules
  echo "Trusted IP filter disabled; stored addresses were preserved"
}

trusted_ip_status() {
  local count=0
  if ip_filter_enabled; then
    echo "filter: enabled"
  else
    echo "filter: disabled"
  fi
  echo "addresses:"
  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    echo "  ${entry}"
    count=$((count + 1))
  done < <(trusted_ip_list)
  [[ "$count" -gt 0 ]] || echo "  (none)"
  echo "scope: API Apache/PHP access only; SIP/RTP/AMI/WebRTC/SSH firewall rules are unchanged"
}

https_enable() {
  https_available || die "HTTPS is not available on this Apache host; refusing to require HTTPS"
  set_config_key "automasapi_require_https" "1"
  apply_api_access_rules
  echo "HTTPS required for the API"
}

https_disable() {
  set_config_key "automasapi_require_https" "0"
  apply_api_access_rules
  echo "HTTPS requirement disabled; HTTP and HTTPS remain available"
}

https_status() {
  local flag
  flag="$(read_config_value automasapi_require_https)"
  if [[ "$flag" == "1" ]]; then
    echo "require_https: enabled"
  else
    echo "require_https: disabled"
  fi
  if https_available; then
    echo "apache_https: available"
  else
    echo "apache_https: unavailable"
  fi
}

security_status() {
  echo "public_url:     /${PUBLIC_NAME}"
  echo "activation:     $(is_activated && echo active || echo pending)"
  trusted_ip_status
  https_status
  echo "fail2ban:       $([[ -f /etc/fail2ban/jail.d/automasapi.local ]] && echo configured || echo absent)"
  echo "config:         ${CONFIG_ROOT}/automasapi.conf"
  local contexts
  contexts="$(read_config_value automasapi_originate_contexts)"
  echo "originate contexts: ${contexts:-unrestricted (existing dialplan compatibility)}"
  echo "webroot:        $([[ -n "${APACHE_CONF_DIR:-}" && -f "${APACHE_CONF_DIR}/zz-automasapi-webroot.conf" && -f "$STATE_DIR/webroot-security-verified" ]] && echo 'verified at installation' || echo 'not verified')"
  if [[ -r "$STATE_DIR/webshell-scan.latest" ]]; then
    echo "last scan:      $(tail -n 1 "$STATE_DIR/webshell-scan.latest")"
  fi
  echo "incident:       ${LOG_ROOT}/incident-report.txt"
  if [[ -f "${STATE_DIR}/integrity.status" ]]; then
    echo "integrity:      $(tr -d '\r' <"${STATE_DIR}/integrity.status")"
  fi
  if command -v systemctl >/dev/null 2>&1; then
    echo "fail2ban svc:   $(systemctl is-enabled fail2ban 2>/dev/null || echo unknown) / $(systemctl is-active fail2ban 2>/dev/null || echo unknown)"
  fi
  echo "note:           quarantine is not proof that a previously compromised server is clean"
  if [[ -f "${STATE_DIR}/host.previously_compromised" ]]; then
    echo "compromise:     previously compromised; trusted baseline requires verified recovery"
  fi
  if [[ -f "${STATE_DIR}/approved-ssh-ips" || -f "${STATE_DIR}/approved-ami-ips" || -f "${STATE_DIR}/approved-mariadb-ips" ]]; then
    echo "admin ip lists: ssh/ami/mariadb independent of API trusted IPs"
  fi
}

firewall_status() {
  local backend
  if [[ "$(id -u)" -eq 0 ]]; then
    record_service_inventory
  fi
  backend="$(detect_firewall_backend)"
  echo "backend:        ${backend}"
  echo "ssh:            $(detect_ssh_port)"
  echo "http:           $(detect_http_ports | tr '\n' ' ')"
  if [[ -f "${STATE_DIR}/service-ports" ]]; then
    echo "detected:"
    sed 's/^/  /' "${STATE_DIR}/service-ports"
  fi
  echo "api_ip_filter:  Apache/PHP only"
  echo "ami_port:       not opened automatically"
  echo "policy:         additive allows only; existing SIP/RTP/AMI/WebRTC/SSH rules are preserved"
  if command -v ss >/dev/null 2>&1; then
    echo "listeners:"
    ss -lntup 2>/dev/null | awk 'NR==1 || /:22 |:5038 |:80 |:443 |:5060 |:5061 |:8088 |:8089 / {print "  "$0}'
  fi
}

apache_conflict_approval_file() {
  printf '%s\n' "${STATE_DIR}/apache.migrate.approved"
}

apache_file_targets_api() {
  local file="$1"
  [[ -f "$file" ]] || return 1
  grep -Eq "${PUBLIC_ROOT}|${PUBLIC_URL_PATH}|/var/www/html/pbxapi|/pbxapi|/automasapi" "$file"
}

apache_htaccess_is_automas_managed() {
  local file="$1"
  [[ -f "$file" ]] || return 1
  grep -Eq 'Automas API public protection' "$file" && return 0
  grep -Eq 'RewriteRule \.\* index\.php' "$file" && grep -Eq 'RewriteRule \^\$ index\.html' "$file"
}

apache_file_has_ip_restrictions() {
  local file="$1"
  [[ -f "$file" ]] || return 1
  grep -Eiq 'Require[[:space:]]+ip|Allow[[:space:]]+from|Deny[[:space:]]+from|Require[[:space:]]+host' "$file"
}

apache_file_has_restrictions() {
  local file="$1"
  local stripped
  [[ -f "$file" ]] || return 1
  if apache_htaccess_is_automas_managed "$file"; then
    apache_file_has_ip_restrictions "$file"
    return
  fi
  apache_file_has_ip_restrictions "$file" && return 0
  stripped="$(awk '
    BEGIN { skip=0 }
    /<FilesMatch/ { skip=1 }
    skip==0 { print }
    /<\/FilesMatch>/ { skip=0 }
  ' "$file")"
  printf '%s\n' "$stripped" | grep -Eiq 'Require[[:space:]]+all[[:space:]]+denied'
}

extract_apache_allowed_ips() {
  local file="$1"
  [[ -f "$file" ]] || return 0
  awk '
    BEGIN { IGNORECASE=1 }
    {
      line=$0
      sub(/#.*/, "", line)
      if (match(line, /Require[[:space:]]+ip[[:space:]]+/)) {
        rest=substr(line, RSTART+RLENGTH)
        n=split(rest, parts, /[[:space:]]+/)
        for (i=1; i<=n; i++) if (parts[i] != "") print parts[i]
      } else if (match(line, /Allow[[:space:]]+from[[:space:]]+/)) {
        rest=substr(line, RSTART+RLENGTH)
        n=split(rest, parts, /[[:space:]]+/)
        for (i=1; i<=n; i++) if (parts[i] != "" && parts[i] != "all") print parts[i]
      }
    }
  ' "$file"
}

collect_apache_api_conflicts() {
  local file
  APACHE_CONFLICT_FILES=()
  APACHE_CONFLICT_IPS=()
  local seen_ips=""
  local candidates=()
  [[ -n "$APACHE_CONF_DIR" ]] && candidates+=("$APACHE_CONF_DIR")
  [[ -d /etc/httpd/conf.d ]] && candidates+=("/etc/httpd/conf.d")
  [[ -d /etc/apache2/conf-enabled ]] && candidates+=("/etc/apache2/conf-enabled")
  [[ -d /etc/apache2/conf-available ]] && candidates+=("/etc/apache2/conf-available")
  for dir in "${candidates[@]:-}"; do
    [[ -d "$dir" ]] || continue
    while IFS= read -r -d '' file; do
      [[ "$(basename "$file")" == "automasapi.conf" ]] && continue
      apache_file_targets_api "$file" || continue
      apache_file_has_restrictions "$file" || continue
      APACHE_CONFLICT_FILES+=("$file")
    done < <(find "$dir" -maxdepth 1 -type f \( -name '*.conf' -o -name '*.conf.disabled' \) -print0 2>/dev/null)
  done
  if [[ -f "${PUBLIC_ROOT}/.htaccess" ]]; then
    if apache_file_has_restrictions "${PUBLIC_ROOT}/.htaccess"; then
      APACHE_CONFLICT_FILES+=("${PUBLIC_ROOT}/.htaccess")
    fi
  fi
  if [[ -f "${ORIGINAL_LEGACY_BACKUP}/pbxapi.htaccess" ]]; then
    if apache_file_has_restrictions "${ORIGINAL_LEGACY_BACKUP}/pbxapi.htaccess"; then
      APACHE_CONFLICT_FILES+=("${ORIGINAL_LEGACY_BACKUP}/pbxapi.htaccess")
    fi
  fi
  for file in "${APACHE_CONFLICT_FILES[@]:-}"; do
    [[ -n "$file" ]] || continue
    while IFS= read -r ip; do
      [[ -n "$ip" ]] || continue
      if [[ " $seen_ips " != *" $ip "* ]]; then
        APACHE_CONFLICT_IPS+=("$ip")
        seen_ips+=" $ip"
      fi
    done < <(extract_apache_allowed_ips "$file")
  done
}

apache_conflict_dedicated_file() {
  local file="$1"
  local base
  base="$(basename "$file")"
  case "$base" in
    pbxapi.conf|pbxapi*.conf|automasapi-legacy*.conf|legacy-pbxapi.conf)
      return 0
      ;;
  esac
  return 1
}

apache_conflict_snapshot_file() {
  printf '%s\n' "${STATE_DIR}/apache.conflicts.snapshot"
}

snapshot_legacy_apache_restrictions() {
  local snap file
  mkdir -p "$STATE_DIR"
  snap="$(apache_conflict_snapshot_file)"
  if [[ -f "$snap" && -f "${STATE_DIR}/steps/deploy" ]]; then
    return 0
  fi
  collect_apache_api_conflicts
  : >"$snap"
  for file in "${APACHE_CONFLICT_FILES[@]:-}"; do
    [[ -n "$file" ]] || continue
    printf '%s\n' "$file" >>"$snap"
  done
  if [[ "${#APACHE_CONFLICT_FILES[@]}" -gt 0 ]]; then
    log "Recorded genuine Apache API restrictions before deployment"
  fi
}

migrate_apache_api_restrictions() {
  local approve="${1:-0}"
  local file ip op snap
  snap="$(apache_conflict_snapshot_file)"
  if [[ -f "$snap" ]]; then
    APACHE_CONFLICT_FILES=()
    APACHE_CONFLICT_IPS=()
    while IFS= read -r file; do
      [[ -n "$file" && -f "$file" ]] || continue
      apache_file_has_restrictions "$file" || continue
      APACHE_CONFLICT_FILES+=("$file")
    done <"$snap"
    if [[ -f "${ORIGINAL_LEGACY_BACKUP}/pbxapi.htaccess" ]] && apache_file_has_restrictions "${ORIGINAL_LEGACY_BACKUP}/pbxapi.htaccess"; then
      APACHE_CONFLICT_FILES+=("${ORIGINAL_LEGACY_BACKUP}/pbxapi.htaccess")
    fi
    for file in "${APACHE_CONFLICT_FILES[@]:-}"; do
      [[ -n "$file" ]] || continue
      while IFS= read -r ip; do
        [[ -n "$ip" ]] || continue
        APACHE_CONFLICT_IPS+=("$ip")
      done < <(extract_apache_allowed_ips "$file")
    done
  else
    collect_apache_api_conflicts
  fi
  if [[ "${#APACHE_CONFLICT_FILES[@]}" -eq 0 ]]; then
    return 0
  fi
  log "Detected existing Apache API restrictions:"
  for file in "${APACHE_CONFLICT_FILES[@]}"; do
    log "  ${file}"
  done
  if [[ "${#APACHE_CONFLICT_IPS[@]}" -gt 0 ]]; then
    log "Existing allowed IPs: ${APACHE_CONFLICT_IPS[*]}"
  fi
  if [[ "$approve" != "1" && ! -f "$(apache_conflict_approval_file)" ]]; then
    die "Existing Apache API restrictions require operator approval. Re-run with --migrate-apache-ips or create $(apache_conflict_approval_file)"
  fi
  if [[ "${#APACHE_CONFLICT_IPS[@]}" -gt 0 ]]; then
    trusted_ip_add "${APACHE_CONFLICT_IPS[@]}"
    op="$(operator_source_ip || true)"
    if [[ -n "$op" ]] && ! list_covers_ip "$op"; then
      trusted_ip_add "$op"
      log "Added current operator address ${op} so the migrated IP filter cannot lock out this session"
    fi
    trusted_ip_enable
  fi
  for file in "${APACHE_CONFLICT_FILES[@]}"; do
    if apache_conflict_dedicated_file "$file"; then
      mv -f "$file" "${file}.disabled-by-automasapi"
      log "Disabled dedicated API restriction file ${file}; unrelated Apache security rules were preserved"
    else
      log "Preserved ${file}; migrated API allow rules without removing unrelated directives"
    fi
  done
}

THEME_NAME="automas_issabel"
THEME_CONF="${CONFIG_ROOT}/theme.conf"

theme_package_dir() {
  local candidate
  for candidate in \
    "${PKG_DIR:-}/themes/${THEME_NAME}" \
    "${SHARE_ROOT}/themes/${THEME_NAME}" \
    "${APP_ROOT}/themes/${THEME_NAME}" \
    "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/themes/${THEME_NAME}"
  do
    if [[ -n "$candidate" && -f "${candidate}/themesetup.php" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

detect_issabel_themes_dir() {
  local dir
  for dir in /var/www/html/themes /var/www/html/admin/themes /usr/share/issabel/themes /var/www/html/libs/themes; do
    if [[ -d "$dir" ]]; then
      printf '%s\n' "$dir"
      return 0
    fi
  done
  return 1
}

issabel_settings_db() {
  local candidate
  for candidate in /var/www/db/settings.db /var/www/html/../db/settings.db /var/lib/issabel/settings.db; do
    if [[ -f "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

issabel_settings_get() {
  local key="$1" db php_bin value=""
  db="$(issabel_settings_db || true)"
  [[ -n "$db" ]] || return 1
  php_bin="${PHP_BIN:-php}"
  if command -v "$php_bin" >/dev/null 2>&1; then
    value="$("$php_bin" -r '
      $db = $argv[1]; $key = $argv[2];
      try {
        $pdo = new PDO("sqlite:" . $db);
        $st = $pdo->prepare("SELECT value FROM settings WHERE key = ?");
        $st->execute(array($key));
        $row = $st->fetch(PDO::FETCH_NUM);
        if ($row && isset($row[0])) { echo $row[0]; }
      } catch (Exception $e) {}
    ' "$db" "$key" 2>/dev/null || true)"
  elif command -v sqlite3 >/dev/null 2>&1; then
    value="$(sqlite3 "$db" "SELECT value FROM settings WHERE key='${key}' LIMIT 1;" 2>/dev/null || true)"
  fi
  value="$(printf '%s' "$value" | tr -d '\r')"
  [[ -n "$value" ]] || return 1
  printf '%s\n' "$value"
}

issabel_settings_set() {
  local key="$1" value="$2" db php_bin
  db="$(issabel_settings_db || true)"
  [[ -n "$db" ]] || return 1
  php_bin="${PHP_BIN:-php}"
  if command -v "$php_bin" >/dev/null 2>&1; then
    "$php_bin" -r '
      $db = $argv[1]; $key = $argv[2]; $value = $argv[3];
      $pdo = new PDO("sqlite:" . $db);
      $st = $pdo->prepare("SELECT COUNT(*) FROM settings WHERE key = ?");
      $st->execute(array($key));
      $count = (int)$st->fetchColumn();
      if ($count > 0) {
        $up = $pdo->prepare("UPDATE settings SET value = ? WHERE key = ?");
        $up->execute(array($value, $key));
      } else {
        $ins = $pdo->prepare("INSERT INTO settings (value, key) VALUES (?, ?)");
        $ins->execute(array($value, $key));
      }
    ' "$db" "$key" "$value"
    return 0
  fi
  if command -v sqlite3 >/dev/null 2>&1; then
    sqlite3 "$db" "UPDATE settings SET value='${value}' WHERE key='${key}'; INSERT INTO settings (value, key) SELECT '${value}', '${key}' WHERE NOT EXISTS (SELECT 1 FROM settings WHERE key='${key}');"
    return 0
  fi
  return 1
}

theme_dir_valid() {
  local dir="$1"
  [[ -d "$dir" && -f "${dir}/_common/index.tpl" && -f "${dir}/_common/_menu.tpl" && -f "${dir}/_common/login.tpl" ]]
}

issabel_version_detected() {
  local value=""
  value="$(issabel_settings_get issabel_version_release || true)"
  if [[ -z "$value" && -f /etc/issabel.conf ]]; then
    value="$(awk -F= 'BEGIN{IGNORECASE=1} /^[[:space:]]*issabel_version[[:space:]]*=/ {gsub(/\r/,"",$2); gsub(/^[[:space:]]+|[[:space:]]+$/,"",$2); print $2}' /etc/issabel.conf | tail -n1)"
  fi
  printf '%s\n' "${value:-unknown}"
}

current_issabel_theme() {
  local value="" themes_dir theme
  themes_dir="$(detect_issabel_themes_dir || true)"
  value="$(issabel_settings_get theme || true)"
  value="$(printf '%s' "$value" | tr -d '[:space:]"')"
  if [[ -n "$value" && "$value" =~ ^[A-Za-z0-9_]+$ ]]; then
    if [[ -z "$themes_dir" || -d "${themes_dir}/${value}" ]]; then
      printf '%s\n' "$value"
      return 0
    fi
  fi
  if [[ -f /etc/issabel.conf ]]; then
    value="$(awk -F= '
      BEGIN { IGNORECASE=1 }
      /^[[:space:]]*(mainTheme|theme)[[:space:]]*=/ {
        gsub(/\r/, "", $2)
        gsub(/["[:space:]]/, "", $2)
        print $2
      }
    ' /etc/issabel.conf | tail -n1)"
    if [[ -n "$value" && "$value" != "default" && -n "$themes_dir" && -d "${themes_dir}/${value}" ]]; then
      printf '%s\n' "$value"
      return 0
    fi
  fi
  if [[ -n "$themes_dir" ]]; then
    for theme in tenant elastixneo automas_issabel blackmin giox default; do
      if theme_dir_valid "${themes_dir}/${theme}"; then
        printf '%s\n' "$theme"
        return 0
      fi
    done
    for theme in "$themes_dir"/*; do
      if theme_dir_valid "$theme"; then
        printf '%s\n' "$(basename "$theme")"
        return 0
      fi
    done
  fi
  printf '%s\n' "tenant"
}

set_issabel_theme() {
  local name="$1"
  [[ "$name" =~ ^[A-Za-z0-9_]+$ ]] || die "Invalid theme name"
  if ! issabel_settings_set theme "$name"; then
    log "WARNING: unable to write Issabel settings theme key; CSS modernization still applied"
  fi
  if [[ -f /etc/issabel.conf ]]; then
    if grep -Eq '^[[:space:]]*mainTheme[[:space:]]*=' /etc/issabel.conf; then
      sed -i -E "s/^[[:space:]]*mainTheme[[:space:]]*=.*/mainTheme=${name}/" /etc/issabel.conf
    fi
  fi
}

theme_clear_caches() {
  local dir
  for dir in \
    /var/www/html/var/templates_c \
    /var/www/html/templates_c \
    /var/www/html/admin/templates_c \
    /tmp/templates_c \
    /var/lib/issabel/templates_c
  do
    if [[ -d "$dir" ]]; then
      find "$dir" -mindepth 1 -maxdepth 1 -exec rm -rf {} \;
    fi
  done
}

theme_apply_permissions() {
  local dest="$1"
  [[ -d "$dest" ]] || return 0
  [[ -n "$WEB_USER" ]] || detect_runtime
  chown -R "${WEB_USER}:${WEB_GROUP}" "$dest"
  find "$dest" -type d -exec chmod 0755 {} \;
  find "$dest" -type f -exec chmod 0644 {} \;
  [[ -f "$THEME_CONF" ]] && chown root:"$WEB_GROUP" "$THEME_CONF" && chmod 0640 "$THEME_CONF"
  if command -v restorecon >/dev/null 2>&1; then
    restorecon -RF "$dest" >/dev/null 2>&1 || true
  fi
}

theme_replace_branding_default() {
  local key="$1" old="$2" new="$3" current=""
  [[ -f "$THEME_CONF" ]] || return 0
  current="$(awk -F= -v k="$key" '$1==k {print $2}' "$THEME_CONF" | tail -n1 | tr -d '\r')"
  if [[ "$current" == "$old" ]]; then
    if grep -q "^${key}=" "$THEME_CONF"; then
      sed -i "s|^${key}=.*|${key}=${new}|" "$THEME_CONF"
    fi
  fi
}

theme_migrate_branding_defaults() {
  theme_replace_branding_default favicon "images/issabel_logo_mini2.png" "favicon.ico"
  theme_replace_branding_default color_sidebar "#111827" "#0b1f3a"
  theme_replace_branding_default color_sidebar "#10151b" "#0b1f3a"
  theme_replace_branding_default color_header "#1f2937" "#ffffff"
  theme_replace_branding_default color_bg "#f3f4f6" "#f3f6fb"
  theme_replace_branding_default color_bg "#eef1f4" "#f3f6fb"
  theme_replace_branding_default color_text "#111827" "#1a2332"
  theme_replace_branding_default color_text "#1a1f26" "#1a2332"
  theme_replace_branding_default color_muted "#6b7280" "#5b6b7c"
  theme_replace_branding_default color_muted "#5c6770" "#5b6b7c"
  theme_replace_branding_default color_border "#e5e7eb" "#d5deea"
  theme_replace_branding_default color_border "#d7dee6" "#d5deea"
}

theme_ensure_branding_key() {
  local key="$1" value="$2"
  [[ -f "$THEME_CONF" ]] || return 0
  if ! grep -q "^${key}=" "$THEME_CONF"; then
    printf '%s=%s\n' "$key" "$value" >>"$THEME_CONF"
  fi
}

theme_ensure_branding_keys() {
  theme_ensure_branding_key company_name "Automas Technologies"
  theme_ensure_branding_key product_name "Automas PBX"
  theme_ensure_branding_key website "https://www.automas.com.bd/"
  theme_ensure_branding_key login_text "Sign in to Automas PBX"
  theme_ensure_branding_key about_label "About Automas PBX"
  theme_ensure_branding_key password_label "Change Automas PBX Password"
  theme_ensure_branding_key website_label "Automas Technologies"
  theme_ensure_branding_key dashboard_heading "Automas PBX"
}

theme_ensure_branding_conf() {
  mkdir -p "$CONFIG_ROOT"
  if [[ ! -f "$THEME_CONF" ]]; then
    if [[ -f "${PKG_DIR:-}/config/theme.conf.example" ]]; then
      cp -a "${PKG_DIR}/config/theme.conf.example" "$THEME_CONF"
    elif [[ -f "${SHARE_ROOT}/config/theme.conf.example" ]]; then
      cp -a "${SHARE_ROOT}/config/theme.conf.example" "$THEME_CONF"
    else
      cat >"$THEME_CONF" <<'EOF'
company_name=Automas Technologies
product_name=Automas PBX
website=https://www.automas.com.bd/
login_text=Sign in to Automas PBX
about_label=About Automas PBX
password_label=Change Automas PBX Password
website_label=Automas Technologies
dashboard_heading=Automas PBX
logo_login=images/issabel_logo_mini.png
logo_sidebar=images/issabel_logo_mini2.png
favicon=favicon.ico
color_primary=#f15a24
color_primary_dark=#c44512
color_sidebar=#0b1f3a
color_header=#ffffff
color_bg=#f3f6fb
color_surface=#ffffff
color_text=#1a2332
color_muted=#5b6b7c
color_border=#d5deea
color_danger=#b91c1c
color_success=#047857
EOF
    fi
  fi
  theme_ensure_branding_keys
}

theme_generate_branding() {
  local dest="$1"
  local php_bin="${PHP_BIN:-php}"
  [[ -f "${dest}/generate-branding.php" ]] || return 1
  command -v "$php_bin" >/dev/null 2>&1 || php_bin="$(command -v php || true)"
  [[ -n "$php_bin" ]] || return 1
  "$php_bin" "${dest}/generate-branding.php" >/dev/null
}

theme_package_version() {
  local src ver=""
  src="$(theme_package_dir || true)"
  if [[ -n "${PKG_DIR:-}" && -f "${PKG_DIR}/VERSION" ]]; then
    ver="$(tr -d '[:space:]' <"${PKG_DIR}/VERSION")"
  elif [[ -f "${SHARE_ROOT}/VERSION" ]]; then
    ver="$(tr -d '[:space:]' <"${SHARE_ROOT}/VERSION")"
  elif [[ -f "${APP_ROOT}/VERSION" ]]; then
    ver="$(tr -d '[:space:]' <"${APP_ROOT}/VERSION")"
  fi
  printf '%s\n' "${ver:-1.0.2}"
}

theme_write_overlay() {
  local file="$1" import_path="$2" version="$3"
  mkdir -p "$(dirname "$file")"
  cat >"$file" <<EOF
/* Automas managed overlay ${version} */
@import url("${import_path}?v=${version}");
EOF
}

theme_last_stylesheet() {
  local tpl="$1" href="" line
  [[ -f "$tpl" ]] || return 1
  while IFS= read -r line; do
    line="${line#href=\"}"
    line="${line%\"}"
    line="${line%%\?*}"
    [[ "$line" == http* || "$line" == //* ]] && continue
    [[ "$line" == *libs/* ]] && continue
    href="$line"
  done < <(grep -Eo 'href="[^"]+\.css[^"]*"' "$tpl")
  [[ -n "$href" ]] || return 1
  if [[ "$href" == *themes/* ]]; then
    href="${href##*themes/}"
    href="${href#*/}"
  fi
  if [[ "$href" == *css/* ]]; then
    href="css/${href##*css/}"
  else
    href="${href##*/}"
  fi
  printf '%s\n' "$href"
}

theme_management_enabled() {
  [[ "${INSTALL_AUTOMAS_THEME:-0}" == "1" ]] && return 0
  [[ -f "${STATE_DIR}/theme.managed" ]] && return 0
  return 1
}

theme_favicon_conf_paths() {
  if [[ -d /etc/httpd/conf.d ]]; then
    printf '%s\n' /etc/httpd/conf.d/automas-favicon.conf
  elif [[ -d /etc/apache2/conf-available ]]; then
    printf '%s\n' /etc/apache2/conf-available/automas-favicon.conf
  fi
}

theme_favicon_reload_apache() {
  if command -v apachectl >/dev/null 2>&1; then
    apachectl graceful >/dev/null 2>&1 || true
  elif command -v systemctl >/dev/null 2>&1; then
    systemctl reload httpd >/dev/null 2>&1 || systemctl reload apache2 >/dev/null 2>&1 || true
  fi
}

theme_favicon_remove_conf() {
  local conf
  conf="$(theme_favicon_conf_paths || true)"
  [[ -n "$conf" ]] || return 0
  rm -f "$conf" /etc/apache2/conf-enabled/automas-favicon.conf
  theme_favicon_reload_apache
}

theme_apply_favicon() {
  local dest="$1" src favicon_src="" conf="" current=""
  theme_management_enabled || return 0
  src="$(theme_package_dir || true)"
  if [[ -n "$src" && -f "${src}/favicon.ico" ]]; then
    favicon_src="${src}/favicon.ico"
  elif [[ -f "${dest}/favicon.ico" ]]; then
    favicon_src="${dest}/favicon.ico"
  fi
  [[ -n "$favicon_src" ]] || return 0
  mkdir -p "$dest"
  cp -a "$favicon_src" "${dest}/favicon.ico"
  chmod 0644 "${dest}/favicon.ico" || true
  current="$(current_issabel_theme || true)"
  if [[ "$current" != "$THEME_NAME" && "${INSTALL_AUTOMAS_THEME:-0}" != "1" && "${THEME_ACTIVATE:-0}" != "1" ]]; then
    theme_favicon_remove_conf
    return 0
  fi
  if [[ -d /var/www/html ]]; then
    cp -a "$favicon_src" /var/www/html/favicon.ico
    chmod 0644 /var/www/html/favicon.ico || true
    if [[ -n "${WEB_USER:-}" ]]; then
      chown "${WEB_USER}:${WEB_GROUP}" /var/www/html/favicon.ico 2>/dev/null || true
    fi
  fi
  touch "${dest}/favicon.ico" /var/www/html/favicon.ico 2>/dev/null || true
  conf="$(theme_favicon_conf_paths || true)"
  if [[ -n "$conf" ]]; then
    cat >"$conf" <<'EOF'
# Automas favicon cache handling. Installed only while Automas theme management is enabled.
<IfModule mod_headers.c>
  <Location "/favicon.ico">
    Header set Cache-Control "no-cache, must-revalidate"
  </Location>
</IfModule>
EOF
    if [[ "$conf" == /etc/apache2/conf-available/automas-favicon.conf && -d /etc/apache2/conf-enabled ]]; then
      ln -sfn "$conf" /etc/apache2/conf-enabled/automas-favicon.conf
    fi
    theme_favicon_reload_apache
  fi
  if command -v restorecon >/dev/null 2>&1; then
    restorecon -F "${dest}/favicon.ico" /var/www/html/favicon.ico >/dev/null 2>&1 || true
  fi
}

theme_apply_modern_css() {
  local dest="$1" src version href overlay import_path
  src="$(theme_package_dir)" || die "Automas theme package not found"
  version="$(theme_package_version)"
  mkdir -p "${dest}/css"
  cp -a "${src}/css/automas-modern.css" "${dest}/css/automas-modern.css"
  if theme_css_referenced "$dest" "css/overrides.css" && [[ -f "${src}/css/overrides.css" || -f "${dest}/css/overrides.css" ]]; then
    theme_write_overlay "${dest}/css/overrides.css" "automas-modern.css" "$version"
  fi
  if theme_css_referenced "$dest" "css/theme.css"; then
    theme_write_overlay "${dest}/css/theme.css" "automas-modern.css" "$version"
  fi
  for href in \
    "$(theme_last_stylesheet "${dest}/_common/index.tpl" || true)" \
    "$(theme_last_stylesheet "${dest}/_common/login.tpl" || true)"
  do
    [[ -n "$href" ]] || continue
    [[ "$href" == http* || "$href" == //* ]] && continue
    overlay="${dest}/${href}"
    case "$href" in
      css/*) import_path="automas-modern.css" ;;
      *) import_path="css/automas-modern.css" ;;
    esac
    if [[ "$href" != "css/automas-modern.css" ]]; then
      theme_write_overlay "$overlay" "$import_path" "$version"
    fi
  done
  if theme_css_referenced "$dest" "css/purple.css" && [[ -f "${dest}/css/purple.css" ]]; then
    theme_write_overlay "${dest}/css/purple.css" "automas-modern.css" "$version"
  fi
  if theme_css_referenced "$dest" "css/purple-login.css" && [[ -f "${dest}/css/purple-login.css" ]]; then
    theme_write_overlay "${dest}/css/purple-login.css" "automas-modern.css" "$version"
  fi
  if [[ -f "${src}/.htaccess" ]]; then
    cp -a "${src}/.htaccess" "${dest}/.htaccess"
  fi
  theme_apply_managed_assets "$dest"
  theme_apply_favicon "$dest"
  theme_apply_login_toggle "$dest"
  theme_cleanup_obsolete_assets "$dest"
  printf '%s\n' "$version" >"${dest}/.automas-theme-version"
  touch "${dest}/css/automas-modern.css"
}

theme_css_referenced() {
  local dest="$1" rel="$2"
  [[ -d "${dest}/_common" ]] || return 1
  grep -R --include='*.tpl' -F "$rel" "${dest}/_common" >/dev/null 2>&1
}

theme_is_managed_overlay() {
  local file="$1"
  [[ -f "$file" ]] || return 1
  grep -Fq 'Automas managed overlay' "$file"
}

theme_cleanup_obsolete_assets() {
  local dest="$1" file rel
  [[ -d "$dest" ]] || return 0
  find "$dest" \( -name desktop.ini -o -name Thumbs.db -o -name '*.psd' -o -name '*.bak' -o -name '*.old' -o -name '*.orig' -o -name '*~' \) -delete 2>/dev/null || true
  for file in "${dest}/css/overrides.css" "${dest}/css/theme.css" "${dest}/css/purple.css" "${dest}/css/purple-login.css"; do
    [[ -f "$file" ]] || continue
    rel="${file#${dest}/}"
    if theme_is_managed_overlay "$file" && ! theme_css_referenced "$dest" "$rel"; then
      rm -f "$file"
    fi
  done
}

theme_apply_login_toggle() {
  local dest="$1" src custom tmp
  src="$(theme_package_dir || true)"
  [[ -n "$src" && -f "${src}/js/automas-login.js" ]] || return 0
  mkdir -p "${dest}/js"
  cp -a "${src}/js/automas-login.js" "${dest}/js/automas-login.js"
  chmod 0644 "${dest}/js/automas-login.js" || true
  if [[ -f "${src}/js/theme.js" ]] && grep -R --include='*.tpl' -F 'js/theme.js' "${dest}/_common" >/dev/null 2>&1; then
    cp -a "${src}/js/theme.js" "${dest}/js/theme.js"
    chmod 0644 "${dest}/js/theme.js" || true
  fi
  custom="${dest}/js/neon-custom.js"
  [[ -f "$custom" ]] || return 0
  tmp="$(mktemp)"
  awk '
    BEGIN { skip=0 }
    /^\/\* Automas password view toggle/ { skip=1; next }
    skip && /Automas password view toggle end/ { skip=0; next }
    skip { next }
    { print }
  ' "$custom" >"$tmp"
  cat >>"$tmp" <<'EOF'

/* Automas password view toggle begin */
(function () {
  if (!document.body || !document.body.classList.contains('login-page')) { return; }
  if (window.__automasLoginToggle || document.querySelector('script[data-automas-login]')) { return; }
  var scripts = document.getElementsByTagName('script');
  var base = '';
  var i, src, idx;
  for (i = 0; i < scripts.length; i += 1) {
    src = scripts[i].src || '';
    idx = src.indexOf('/js/neon-custom.js');
    if (idx !== -1) {
      base = src.substring(0, idx);
      break;
    }
  }
  if (!base) { return; }
  var el = document.createElement('script');
  el.src = base + '/js/automas-login.js';
  el.setAttribute('data-automas-login', '1');
  document.body.appendChild(el);
})();
/* Automas password view toggle end */
EOF
  cat "$tmp" >"$custom"
  rm -f "$tmp"
}

theme_backup_managed_css() {
  local dest="$1" themes_dir theme_dir tmp
  themes_dir="$(detect_issabel_themes_dir || true)"
  [[ -n "$themes_dir" ]] || return 0
  theme_dir="${themes_dir}/${THEME_NAME}"
  [[ -d "$theme_dir" ]] || return 0
  tmp="$(mktemp -d)"
  mkdir -p "${tmp}/css"
  local rel
  for rel in css/automas-modern.css css/overrides.css css/theme.css css/purple.css css/purple-login.css css/branding.css js/automas-login.js js/automas-branding.js js/automas-dashboard.js js/theme.js js/neon-custom.js branding.php generate-branding.php branding.conf favicon.ico .htaccess .automas-theme-version; do
    if [[ -f "${theme_dir}/${rel}" ]]; then
      mkdir -p "${tmp}/$(dirname "$rel")"
      cp -a "${theme_dir}/${rel}" "${tmp}/${rel}"
    fi
  done
  tar -C "$tmp" -czf "${dest}/theme-managed-css.tgz" .
  rm -rf "$tmp"
}

theme_preserve_custom_assets() {
  local backup_dir="$1" dest="$2"
  local key path
  [[ -d "$backup_dir" ]] || return 0
  [[ -f "$THEME_CONF" ]] || return 0
  for key in logo_login logo_sidebar favicon; do
    path="$(awk -F= -v k="$key" '$1==k {print $2}' "$THEME_CONF" | tail -n1 | tr -d '\r')"
    [[ -n "$path" ]] || continue
    path="${path#/}"
    if [[ -f "${backup_dir}/${path}" ]]; then
      mkdir -p "$(dirname "${dest}/${path}")"
      cp -a "${backup_dir}/${path}" "${dest}/${path}"
    fi
  done
}

theme_login_has_form() {
  local file="$1"
  [[ -f "$file" ]] || return 1
  grep -Eq 'name=["'\'']input_pass["'\'']|name=["'\'']input_user["'\'']|name=["'\'']submit_login["'\'']' "$file"
}

theme_is_reconstructed() {
  local dir="$1" login
  login="${dir}/_common/login.tpl"
  [[ -d "$dir" ]] || return 1
  if [[ -f "$login" ]] && grep -Eq 'login-screen' "$login"; then
    return 0
  fi
  if [[ -f "$login" ]] && grep -Fq '_branding.tpl' "$login"; then
    if [[ ! -f "${dir}/css/neon-core.css" && ! -f "${dir}/js/neon-login.js" && ! -f "${dir}/content.css" ]]; then
      return 0
    fi
  fi
  if [[ -f "${dir}/branding.php" ]] && grep -Fq 'automas_theme_branding' "${dir}/branding.php"; then
    if [[ ! -f "${dir}/css/neon-core.css" && ! -f "${dir}/js/neon-login.js" && ! -f "${dir}/content.css" ]]; then
      return 0
    fi
  fi
  return 1
}

theme_structure_complete() {
  local dir="$1"
  theme_dir_valid "$dir" || return 1
  theme_is_reconstructed "$dir" && return 1
  theme_login_has_form "${dir}/_common/login.tpl" || return 1
  [[ -f "${dir}/css/neon-core.css" || -f "${dir}/content.css" || -f "${dir}/css/bootstrap.css" ]] || return 1
  [[ -f "${dir}/js/neon-custom.js" || -f "${dir}/js/neon-login.js" || -f "${dir}/themesetup.php" ]] || return 1
  return 0
}

theme_detect_public_native_dir() {
  local themes_dir current previous theme candidate
  themes_dir="$(detect_issabel_themes_dir || true)"
  [[ -n "$themes_dir" ]] || return 1
  current="$(current_issabel_theme || true)"
  previous=""
  [[ -f "${STATE_DIR}/theme.previous" ]] && previous="$(tr -d '[:space:]' <"${STATE_DIR}/theme.previous")"
  for candidate in "$current" "$previous" tenant elastixneo default blackmin giox; do
    [[ -n "$candidate" && "$candidate" != "$THEME_NAME" ]] || continue
    if theme_structure_complete "${themes_dir}/${candidate}"; then
      printf '%s\n' "${themes_dir}/${candidate}"
      return 0
    fi
  done
  for theme in "$themes_dir"/*; do
    [[ -d "$theme" ]] || continue
    candidate="$(basename "$theme")"
    [[ "$candidate" != "$THEME_NAME" ]] || continue
    if theme_structure_complete "$theme"; then
      printf '%s\n' "$theme"
      return 0
    fi
  done
  return 1
}

theme_detect_archived_native_dir() {
  local theme previous=""
  [[ -d "$NATIVE_THEME_STORE" ]] || return 1
  [[ -f "${STATE_DIR}/theme.native_source" ]] && previous="$(tr -d '[:space:]' <"${STATE_DIR}/theme.native_source")"
  if [[ -n "$previous" ]] && theme_structure_complete "${NATIVE_THEME_STORE}/${previous}"; then
    printf '%s\n' "${NATIVE_THEME_STORE}/${previous}"
    return 0
  fi
  for theme in "$NATIVE_THEME_STORE"/*; do
    if theme_structure_complete "$theme"; then
      printf '%s\n' "$theme"
      return 0
    fi
  done
  return 1
}

theme_detect_native_dir() {
  local src
  src="$(theme_detect_public_native_dir || true)"
  if [[ -n "$src" ]]; then
    printf '%s\n' "$src"
    return 0
  fi
  theme_detect_archived_native_dir
}

theme_clone_native() {
  local dest="$1" src tmp
  src="$(theme_detect_native_dir)" || return 1
  tmp="$(mktemp -d)"
  cp -a "${src}/." "$tmp"/
  find "$tmp" \( -name desktop.ini -o -name Thumbs.db -o -name '*.psd' \) -delete
  rm -rf "$dest"
  mkdir -p "$dest"
  cp -a "${tmp}/." "$dest"/
  rm -rf "$tmp"
  printf '%s\n' "$(basename "$src")" >"${STATE_DIR}/theme.native_source"
  log "Created ${THEME_NAME} from native Issabel theme $(basename "$src")"
}

theme_branding_value() {
  local key="$1" fallback="$2" value=""
  if [[ -f "$THEME_CONF" ]]; then
    value="$(awk -F= -v k="$key" '$1==k {print substr($0, index($0, "=") + 1)}' "$THEME_CONF" | tail -n1 | tr -d '\r')"
  fi
  printf '%s\n' "${value:-$fallback}"
}

theme_copy_branding_helpers() {
  local dest="$1" src rel
  src="$(theme_package_dir || true)"
  [[ -n "$src" && -d "$dest" ]] || return 0
  for rel in branding.php generate-branding.php branding.conf js/automas-branding.js js/automas-dashboard.js js/automas-login.js css/automas-modern.css; do
    if [[ -f "${src}/${rel}" ]]; then
      mkdir -p "${dest}/$(dirname "$rel")"
      cp -a "${src}/${rel}" "${dest}/${rel}"
    fi
  done
}

theme_branding_asset_path() {
  local dest="$1" key="$2" fallback="$3" path=""
  path="$(theme_branding_value "$key" "$fallback")"
  path="${path#/}"
  if [[ -n "$path" && -f "${dest}/${path}" ]]; then
    printf '%s\n' "$path"
    return 0
  fi
  printf '%s\n' "$fallback"
}

theme_apply_managed_assets() {
  local dest="$1" src file rel key fallback path
  src="$(theme_package_dir || true)"
  [[ -n "$src" && -d "$dest" ]] || return 1
  mkdir -p "${dest}/images" "${dest}/css" "${dest}/js"
  if [[ -d "${src}/images" ]]; then
    while IFS= read -r -d '' file; do
      rel="${file#${src}/}"
      mkdir -p "${dest}/$(dirname "$rel")"
      cp -a "$file" "${dest}/${rel}"
    done < <(find "${src}/images" -type f \( -iname '*.png' -o -iname '*.gif' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.ico' -o -iname '*.svg' -o -iname '*.webp' \) -print0)
  fi
  for rel in favicon.ico css/automas-modern.css js/automas-login.js js/automas-branding.js js/automas-dashboard.js js/theme.js; do
    if [[ -f "${src}/${rel}" ]]; then
      mkdir -p "${dest}/$(dirname "$rel")"
      cp -a "${src}/${rel}" "${dest}/${rel}"
    fi
  done
  for key in logo_login logo_sidebar favicon; do
    case "$key" in
      logo_login) fallback="images/issabel_logo_mini.png" ;;
      logo_sidebar) fallback="images/issabel_logo_mini2.png" ;;
      *) fallback="favicon.ico" ;;
    esac
    path="$(theme_branding_value "$key" "$fallback")"
    path="${path#/}"
    if [[ -n "$path" && -f "${src}/${path}" ]]; then
      mkdir -p "${dest}/$(dirname "$path")"
      cp -a "${src}/${path}" "${dest}/${path}"
    elif [[ -f "${src}/${fallback}" ]]; then
      mkdir -p "${dest}/$(dirname "$fallback")"
      cp -a "${src}/${fallback}" "${dest}/${fallback}"
    fi
  done
  [[ -f "${dest}/images/issabel_logo_mini.png" && -f "${dest}/images/issabel_logo_mini2.png" && -f "${dest}/favicon.ico" ]]
}

theme_apply_native_branding() {
  local dest="$1" php_bin tmp status
  [[ -d "$dest" ]] || return 1
  php_bin="${PHP_BIN:-}"
  [[ -n "$php_bin" ]] || php_bin="$(command -v php || true)"
  [[ -n "$php_bin" ]] || return 1
  [[ -f "${dest}/branding.php" ]] || return 1
  tmp="$(mktemp)"
  cat >"$tmp" <<'PHP'
<?php
$dest = $argv[1];
require_once $dest . '/branding.php';
$branding = automas_theme_branding();
$companyHtml = htmlspecialchars($branding['company_name'], ENT_QUOTES, 'UTF-8');
$productHtml = htmlspecialchars($branding['product_name'], ENT_QUOTES, 'UTF-8');
$gpl = '© {$AUTOMAS_COPYRIGHT_YEAR} {$AUTOMAS_COMPANY_NAME}. {$AUTOMAS_PRODUCT_NAME} includes Issabel software, licensed under the <a href="http://www.opensource.org/licenses/gpl-license.php" style="text-decoration: none;" target="_blank">GPL</a>.';
$favicon = '    <link rel="icon" href="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_FAVICON}" type="image/x-icon">' . "\n"
    . '    <link rel="shortcut icon" href="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_FAVICON}">';
$assigns = is_file($dest . '/_common/_branding.tpl') ? trim(file_get_contents($dest . '/_common/_branding.tpl')) : '';
if ($assigns === '') {
    fwrite(STDERR, "Branding assigns are missing\n");
    exit(1);
}
$payload = '<div id="automas-branding" hidden data-product="{$AUTOMAS_PRODUCT_NAME}" data-company="{$AUTOMAS_COMPANY_NAME}" data-about="{$AUTOMAS_ABOUT_LABEL}" data-password="{$AUTOMAS_PASSWORD_LABEL}" data-website="{$AUTOMAS_WEBSITE_LABEL}" data-dashboard="{$AUTOMAS_DASHBOARD_HEADING}" data-login="{$AUTOMAS_LOGIN_TEXT}"></div>';
$script = '<script src="{$WEBPATH}themes/{$THEMENAME}/js/automas-branding.js"></script>' . "\n" . '<script src="{$WEBPATH}themes/{$THEMENAME}/js/automas-dashboard.js"></script>';
$loginLogo = '<img src="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_LOGO_LOGIN}" alt="{$AUTOMAS_COMPANY_NAME}" />';
$sidebarLogo = '<img src="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_LOGO_SIDEBAR}" width="120" alt="{$AUTOMAS_COMPANY_NAME}" />';

function automas_write($path, $text) {
    if (file_put_contents($path, $text) === false) {
        fwrite(STDERR, "Unable to update $path\n");
        exit(1);
    }
}

function automas_inline_branding($html, $assigns) {
    $html = preg_replace('/\{include file="[^"]*_branding\.tpl"[^}]*\}\s*/', '', $html);
    $html = preg_replace('/(?:\{assign var="AUTOMAS_[^"]+" value="[^"]*"\}\s*)+/', '', $html);
    return $assigns . "\n" . ltrim($html);
}

function automas_ensure_favicon($html, $favicon) {
    $html = preg_replace(
        '/href="\{\$WEBPATH\}themes\/\{\$THEMENAME\}\/favicon\.ico"/i',
        'href="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_FAVICON}"',
        $html
    );
    if (stripos($html, 'rel="icon"') !== false || stripos($html, "rel='icon'") !== false) {
        return $html;
    }
    if (stripos($html, '</head>') !== false) {
        return preg_replace('/<\/head>/i', $favicon . "\n</head>", $html, 1);
    }
    if (stripos($html, '<head>') !== false) {
        return preg_replace('/<head>/i', "<head>\n" . $favicon, $html, 1);
    }
    return $html;
}

function automas_ensure_gpl($html, $gpl, $companyHtml) {
    $block = $gpl;
    if (preg_match('/<footer\b[^>]*>[\s\S]*<\/footer>/i', $html)) {
        return preg_replace('/<footer\b[^>]*>[\s\S]*<\/footer>/i', '<footer class="main" style="margin-left:16px;">' . "\n            " . $block . "\n        </footer>", $html, 1);
    }
    if (strpos($html, 'login-bottom-links') !== false) {
        return preg_replace(
            '/(<div class="login-bottom-links">)(.*?)(<\/div>)/is',
            '$1' . "\n\t\t\t\t" . $block . "\n\t\t\t$3",
            $html,
            1
        );
    }
    if (strpos($html, 'login-meta') !== false) {
        return preg_replace(
            '/(<footer class="login-meta">)[\s\S]*?(<\/footer>)/i',
            '$1' . "\n        <span>" . $block . "</span>\n    $2",
            $html,
            1
        );
    }
    return $html;
}

function automas_ensure_payload($html, $payload, $script) {
    if (strpos($html, 'id="automas-branding"') === false && strpos($html, "id='automas-branding'") === false) {
        if (stripos($html, '</body>') !== false) {
            $html = preg_replace('/<\/body>/i', $payload . "\n" . $script . "\n</body>", $html, 1);
        } else {
            $html .= "\n" . $payload . "\n" . $script . "\n";
        }
    } elseif (strpos($html, 'js/automas-branding.js') === false) {
        if (stripos($html, '</body>') !== false) {
            $html = preg_replace('/<\/body>/i', $script . "\n</body>", $html, 1);
        } else {
            $html .= "\n" . $script . "\n";
        }
    }
    if (strpos($html, 'js/automas-dashboard.js') === false) {
        $dash = '<script src="{$WEBPATH}themes/{$THEMENAME}/js/automas-dashboard.js"></script>';
        if (stripos($html, '</body>') !== false) {
            $html = preg_replace('/<\/body>/i', $dash . "\n</body>", $html, 1);
        } else {
            $html .= "\n" . $dash . "\n";
        }
    }
    return $html;
}

function automas_brand_login_text($html) {
    $lead = '<p class="description">{$AUTOMAS_LOGIN_TEXT}</p>';
    if (preg_match('/<p class="description">.*?<\/p>/is', $html)) {
        return preg_replace('/<p class="description">.*?<\/p>/is', $lead, $html, 1);
    }
    if (strpos($html, 'AUTOMAS_LOGIN_TEXT') !== false) {
        return $html;
    }
    if (preg_match('/<img[^>]+AUTOMAS_LOGO_LOGIN[^>]*>/i', $html)) {
        return preg_replace('/(<img[^>]+AUTOMAS_LOGO_LOGIN[^>]*>)/i', '$1' . "\n\t\t\t" . $lead, $html, 1);
    }
    if (strpos($html, 'login-header') !== false) {
        return preg_replace('/(<div class="login-content">)/', '$1' . "\n\n\t\t\t" . $lead, $html, 1);
    }
    return $html;
}

$login = $dest . '/_common/login.tpl';
if (is_file($login)) {
    $html = file_get_contents($login);
    $html = preg_replace('#\s*<script[^>]+lottie\.min\.js[^>]*>\s*</script>#i', '', $html);
    $html = preg_replace('/\$\(document\)\.ready\(function\(\)\s*\{\s*var anim;.*?anim\.setSpeed\([^)]*\);\s*\}\);/s', '', $html);
    $replaced = preg_replace(
        '/(?:<!--\s*img[^>]*issabel_logo_mini\.png[^>]*>\s*)?<div id=[\'"]animIssabel[\'"][^>]*>\s*<\/div>/i',
        $loginLogo,
        $html,
        1,
        $count
    );
    if ($count > 0) {
        $html = $replaced;
    } elseif (strpos($html, 'AUTOMAS_LOGO_LOGIN') === false && strpos($html, 'images/issabel_logo_mini.png') === false && strpos($html, 'login-header') !== false) {
        $html = preg_replace(
            '/(<div class="login-content">)/',
            '$1' . "\n\n\t\t\t" . $loginLogo,
            $html,
            1
        );
    }
    $html = str_replace('images/issabel_logo_mini.png', '{$AUTOMAS_LOGO_LOGIN}', $html);
    $html = preg_replace('/<title>.*?<\/title>/is', '<title>{$AUTOMAS_PRODUCT_NAME} - {$PAGE_NAME}</title>', $html, 1);
    $html = preg_replace('/content="Issabel Admin"/i', 'content="{$AUTOMAS_PRODUCT_NAME}"', $html);
    $html = preg_replace('/content="' . preg_quote($companyHtml, '/') . '"/i', 'content="{$AUTOMAS_PRODUCT_NAME}"', $html);
    $html = preg_replace('/alt="Issabel logo"/i', 'alt="{$AUTOMAS_COMPANY_NAME}"', $html);
    $html = preg_replace('/alt="' . preg_quote($companyHtml, '/') . '"/i', 'alt="{$AUTOMAS_COMPANY_NAME}"', $html);
    $html = automas_brand_login_text($html);
    $html = automas_inline_branding($html, $assigns);
    $html = automas_ensure_favicon($html, $favicon);
    $html = automas_ensure_gpl($html, $gpl, $companyHtml);
    $html = automas_ensure_payload($html, $payload, $script);
    automas_write($login, $html);
}

$index = $dest . '/_common/index.tpl';
if (is_file($index)) {
    $html = file_get_contents($index);
    $html = preg_replace('/<title>.*?<\/title>/is', '<title>{$AUTOMAS_DASHBOARD_HEADING} | {$AUTOMAS_COMPANY_NAME}</title>', $html, 1);
    $html = automas_inline_branding($html, $assigns);
    $html = automas_ensure_favicon($html, $favicon);
    $html = automas_ensure_gpl($html, $gpl, $companyHtml);
    $html = automas_ensure_payload($html, $payload, $script);
    automas_write($index, $html);
}

$popup = $dest . '/_common/popup.tpl';
if (is_file($popup)) {
    $html = file_get_contents($popup);
    if (preg_match('/<title>\s*(Issabel|Automas Technologies|' . preg_quote($companyHtml, '/') . '|' . preg_quote($productHtml, '/') . '|[^<{][^<]*)\s*<\/title>/i', $html)
        && strpos($html, '{$titulo}') === false) {
        $html = preg_replace('/<title>.*?<\/title>/is', '<title>{$AUTOMAS_PRODUCT_NAME}</title>', $html, 1);
    }
    $html = automas_inline_branding($html, $assigns);
    $html = automas_ensure_favicon($html, $favicon);
    automas_write($popup, $html);
}

$help = $dest . '/_common/help.tpl';
if (is_file($help)) {
    $html = file_get_contents($help);
    if (preg_match('/<title>\s*Issabel\s*<\/title>/i', $html)) {
        $html = preg_replace('/<title>.*?<\/title>/is', '<title>{$AUTOMAS_PRODUCT_NAME}</title>', $html, 1);
        $html = automas_inline_branding($html, $assigns);
    }
    automas_write($help, $html);
}

$menu = $dest . '/_common/_menu.tpl';
if (is_file($menu)) {
    $html = file_get_contents($menu);
    $html = str_replace('images/issabel_logo_mini2.png', '{$AUTOMAS_LOGO_SIDEBAR}', $html);
    $html = preg_replace(
        '/(<img src="\{\$WEBPATH\}themes\/\{\$THEMENAME\}\/\{\$AUTOMAS_LOGO_SIDEBAR\}"[^>]*alt=")[^"]*(")/i',
        '$1{$AUTOMAS_COMPANY_NAME}$2',
        $html
    );
    $html = preg_replace(
        '/(<img src="\{\$WEBPATH\}themes\/\{\$THEMENAME\}\/\{\$AUTOMAS_LOGO_SIDEBAR\}"(?![^>]*\balt=)[^>]*)(\s*\/?)>/i',
        '$1 alt="{$AUTOMAS_COMPANY_NAME}"$2>',
        $html
    );
    $html = preg_replace(
        '/(<img src="\{\$WEBPATH\}themes\/\{\$THEMENAME\}\/\{\$AUTOMAS_LOGO_SIDEBAR\}"[^>]*alt=")(")/i',
        '$1{$AUTOMAS_COMPANY_NAME}$2',
        $html
    );
    if (strpos($html, 'AUTOMAS_LOGO_SIDEBAR') === false && strpos($html, 'class="logo"') !== false) {
        $html = preg_replace(
            '/(<div class="logo">\s*<a href="index\.php">)/',
            '$1' . "\n                " . $sidebarLogo,
            $html,
            1
        );
    }
    $html = preg_replace(
        '/<a href="http:\/\/www\.issabel\.org"([^>]*)>(\s*<i[^>]*>\s*<\/i>)?\{\$IssabelWebsite\}<\/a>/i',
        '<a href="{$AUTOMAS_WEBSITE}"$1>$2{$AUTOMAS_WEBSITE_LABEL}</a>',
        $html
    );
    $html = str_replace('{$IssabelWebsite}', '{$AUTOMAS_WEBSITE_LABEL}', $html);
    $html = str_replace('{$ABOUT_ISSABEL2}', '{$AUTOMAS_ABOUT_LABEL}', $html);
    $html = str_replace('{$CHANGE_PASSWORD}', '{$AUTOMAS_PASSWORD_LABEL}', $html);
    $html = automas_inline_branding($html, $assigns);
    automas_write($menu, $html);
}

$setup = $dest . '/themesetup.php';
if (is_file($setup)) {
    $php = file_get_contents($setup);
    if (strpos($php, 'automas_theme_apply_smarty_branding') === false) {
        if (strpos($php, 'branding.php') === false) {
            $php = preg_replace('/<\?php\s*/', "<?php\nrequire_once dirname(__FILE__) . '/branding.php';\n", $php, 1);
        }
        $patched = preg_replace(
            '/\n\}\s*\nfunction setIcon\s*\(/',
            "\n    automas_theme_apply_smarty_branding(\$smarty);\n}\nfunction setIcon(",
            $php,
            1,
            $count
        );
        if ($count > 0) {
            $php = $patched;
        }
        automas_write($setup, $php);
    }
}

$enlacer = $dest . '/script/enlacer.js';
if (is_file($enlacer)) {
    $js = file_get_contents($enlacer);
    $js = str_replace(', "Issabel",', ', ' . json_encode($branding['product_name']) . ',', $js);
    automas_write($enlacer, $js);
}
PHP
  "$php_bin" "$tmp" "$dest"
  status=$?
  rm -f "$tmp"
  [[ "$status" -eq 0 ]] || return 1
  grep -Fq 'AUTOMAS_COMPANY_NAME' "${dest}/_common/login.tpl" || return 1
  grep -Fq 'AUTOMAS_COMPANY_NAME' "${dest}/_common/index.tpl" || return 1
  grep -Fq 'AUTOMAS_LOGO_SIDEBAR' "${dest}/_common/_menu.tpl" || return 1
}

theme_archive_native() {
  local src name dest
  mkdir -p "$NATIVE_THEME_STORE"
  chmod 0700 "$NATIVE_THEME_STORE" 2>/dev/null || true
  chown root:root "$NATIVE_THEME_STORE" 2>/dev/null || true
  src="$(theme_detect_public_native_dir || true)"
  if [[ -z "$src" ]]; then
    src="$(theme_detect_archived_native_dir || true)"
    if [[ -n "$src" ]] && theme_structure_complete "$src"; then
      printf '%s\n' "$(basename "$src")" >"${STATE_DIR}/theme.native_source"
      return 0
    fi
    return 1
  fi
  name="$(basename "$src")"
  dest="${NATIVE_THEME_STORE}/${name}"
  rm -rf "$dest"
  mkdir -p "$dest"
  cp -a "${src}/." "$dest"/
  find "$dest" \( -name desktop.ini -o -name Thumbs.db -o -name '*.psd' \) -delete
  chmod -R u+rwX,go-rwx "$dest" 2>/dev/null || true
  chown -R root:root "$dest" 2>/dev/null || true
  theme_structure_complete "$dest" || return 1
  printf '%s\n' "$name" >"${STATE_DIR}/theme.native_source"
  log "Preserved recoverable native theme ${name} outside the web root"
}

theme_restore_archived_native() {
  local name="$1" themes_dir src dest
  themes_dir="$(detect_issabel_themes_dir || true)"
  [[ -n "$themes_dir" && -n "$name" ]] || return 1
  dest="${themes_dir}/${name}"
  if theme_structure_complete "$dest"; then
    theme_apply_permissions "$dest"
    return 0
  fi
  src="${NATIVE_THEME_STORE}/${name}"
  if ! theme_structure_complete "$src"; then
    src="$(theme_detect_archived_native_dir || true)"
  fi
  theme_structure_complete "$src" || return 1
  rm -rf "$dest"
  mkdir -p "$dest"
  cp -a "${src}/." "$dest"/
  theme_apply_permissions "$dest"
  theme_structure_complete "$dest" || return 1
  log "Restored native theme $(basename "$src") from the protected archive"
}

theme_retire_unused_public_themes() {
  local themes_dir theme keep current
  themes_dir="$(detect_issabel_themes_dir || true)"
  [[ -n "$themes_dir" ]] || return 0
  current="$(current_issabel_theme || true)"
  if [[ "$current" != "$THEME_NAME" ]]; then
    log "Preserving public themes because ${THEME_NAME} is not the active Issabel theme"
    return 0
  fi
  theme_archive_native || {
    log "WARNING: native theme archive was not created; unused public themes were preserved"
    return 0
  }
  for theme in "$themes_dir"/*; do
    [[ -d "$theme" ]] || continue
    keep="$(basename "$theme")"
    [[ "$keep" == "$THEME_NAME" ]] && continue
    rm -rf "$theme"
    log "Removed unused public theme ${keep}"
  done
}

theme_finalize_activation() {
  local current
  current="$(current_issabel_theme || true)"
  [[ "$current" == "$THEME_NAME" ]] || return 0
  theme_retire_unused_public_themes
}

# Narrow web-root rules: no blanket PHP deny, no auth override, existing directives kept.
webroot_rules() {
  cat <<'RULES'
Options -Indexes
<FilesMatch "(?i)(^\.|\.(tpl|sql|sqlite3?|db|bak|old|orig|save|swp|log|ini|env|pem|key|sh|conf|cfg|inc|yml|yaml)(~)?$|~$)">
    Require all denied
</FilesMatch>
RULES
}

webroot_http_code() {
  http_status "$1"
}

webroot_reload() {
  if command -v apachectl >/dev/null 2>&1; then
    apachectl configtest >/dev/null || return 1
  elif [[ -n "$APACHE_BIN" ]]; then
    "$APACHE_BIN" -t >/dev/null || return 1
  else
    return 1
  fi
  if command -v systemctl >/dev/null 2>&1; then
    systemctl reload "$APACHE_SERVICE" >/dev/null 2>&1 && return 0
    systemctl reload httpd >/dev/null 2>&1 && return 0
    systemctl reload apache2 >/dev/null 2>&1 && return 0
  fi
  if command -v apachectl >/dev/null 2>&1; then
    apachectl graceful >/dev/null || return 1
    return 0
  fi
  return 1
}

webroot_verify() {
  local origin="$1" probe="$2" old_gui="$3" code file api_code
  code="$(webroot_http_code "$origin/index.php")"
  [[ "$code" =~ ^[23][0-9][0-9]$ || ( "$code" == "$old_gui" && "$code" =~ ^40[13]$ ) ]] || return 1
  code="$(webroot_http_code "$origin/$probe/test.css")"
  [[ "$code" == 200 ]] || return 1
  for file in "$probe/" "$probe/private.tpl" "$probe/private.sql"; do
    code="$(webroot_http_code "$origin/$file")"
    [[ "$code" == 403 || "$code" == 404 ]] || return 1
  done
  if [[ -n "${PUBLIC_URL_PATH:-}" ]]; then
    api_code="$(webroot_http_code "$origin${PUBLIC_URL_PATH}/authenticate")"
    [[ "$api_code" == 200 || "$api_code" == 401 || "$api_code" == 405 ]] || return 1
  fi
  if [[ -f /var/www/html/configs/default.conf.php ]]; then
    code="$(webroot_http_code "$origin/configs/default.conf.php")"
    [[ "$code" == 403 || "$code" == 404 ]] || return 1
  fi
  if [[ -f /var/www/html/libs/misc.lib.php ]]; then
    code="$(webroot_http_code "$origin/libs/misc.lib.php")"
    [[ "$code" == 403 || "$code" == 404 ]] || return 1
  fi
  if [[ -f /var/www/html/captures/mermaid.min.js ]]; then
    code="$(webroot_http_code "$origin/captures/mermaid.min.js")"
    [[ "$code" == 200 ]] || return 1
  fi
  if [[ -f /var/www/html/index.php ]]; then
    code="$(webroot_http_code "$origin/index.php")"
    [[ "$code" =~ ^[23][0-9][0-9]$ || "$code" =~ ^40[13]$ ]] || return 1
  fi
  return 0
}

restore_webroot_hardening() {
  local work="$1" ht conf
  ht="/var/www/html/.htaccess"
  conf="${APACHE_CONF_DIR}/zz-automasapi-webroot.conf"
  if [[ -f "$work/htaccess" ]]; then
    cp -p "$work/htaccess" "$ht"
  else
    rm -f -- "$ht"
  fi
  if [[ -f "$work/apache.conf" ]]; then
    cp -p "$work/apache.conf" "$conf"
  else
    rm -f -- "$conf"
    if [[ "$APACHE_CONF_DIR" == /etc/apache2/conf-available ]]; then
      a2disconf zz-automasapi-webroot >/dev/null 2>&1 || true
    fi
  fi
  if command -v restorecon >/dev/null 2>&1; then
    restorecon "$ht" "$conf" >/dev/null 2>&1 || true
  fi
  webroot_reload || log "ERROR: Apache recovery reload failed; inspect existing Apache configuration"
}

apply_webroot_hardening() {
  local root=/var/www/html ht conf work tmp probe origin code
  local -a origins=() baseline=()
  ht="$root/.htaccess"
  [[ -n "$APACHE_CONF_DIR" ]] || detect_runtime
  conf="$APACHE_CONF_DIR/zz-automasapi-webroot.conf"
  [[ -d "$root" && ! -L "$root" && -n "$APACHE_CONF_DIR" && -n "$APACHE_BIN" ]] || die "Unable to detect Issabel web root/Apache"
  [[ ! -L "$ht" && ! -L "$conf" ]] || die "Refusing to replace symlinked web-root security configuration"
  [[ ! -e "$ht" || -f "$ht" ]] || die "Invalid web-root .htaccess"
  [[ ! -e "$conf" || -f "$conf" ]] || die "Invalid managed Apache configuration"
  work="$(mktemp -d "$STATE_DIR/webroot.XXXXXX")"
  [[ ! -f "$ht" ]] || cp -p "$ht" "$work/htaccess"
  [[ ! -f "$conf" ]] || cp -p "$conf" "$work/apache.conf"
  if [[ -f "$conf" ]] && ! grep -Fxq '# Automas managed webroot security' "$conf"; then
    rm -rf -- "$work"
    die "Existing unmanaged $conf; web-root rules not changed"
  fi
  probe="$(mktemp -d "$root/automas-health.XXXXXXXX")"
  chmod 0755 "$probe"
  printf '/* Automas security probe */\n' >"$probe/test.css"
  printf 'harmless test\n' >"$probe/private.tpl"
  printf 'harmless test\n' >"$probe/private.sql"
  chmod 0644 "$probe/"*
  if command -v restorecon >/dev/null 2>&1; then restorecon -R "$probe" >/dev/null 2>&1 || true; fi
  for origin in http://127.0.0.1 https://127.0.0.1; do
    code="$(webroot_http_code "$origin/${probe##*/}/test.css")"
    if [[ "$code" == 200 ]]; then
      origins+=("$origin")
      baseline+=("$(webroot_http_code "$origin/index.php")")
    fi
  done
  if [[ "${#origins[@]}" -eq 0 ]]; then
    rm -rf -- "$probe" "$work"
    die "No local Apache virtual host could serve the public CSS probe; web-root rules not changed"
  fi
  tmp="$(mktemp "$root/.automas-htaccess.XXXXXXXX")"
  if [[ -f "$ht" ]]; then
    if ! awk '
      $0 == "# BEGIN AUTOMAS WEBROOT SECURITY" {if (inside || seen++) exit 1; inside=1; next}
      $0 == "# END AUTOMAS WEBROOT SECURITY" {if (!inside) exit 1; inside=0; next}
      !inside {print}
      END {if (inside) exit 1}
    ' "$ht" >"$tmp"; then
      rm -rf -- "$probe" "$work"; rm -f -- "$tmp"
      die "Malformed managed .htaccess block; existing rules preserved"
    fi
  fi
  {
    printf '\n# BEGIN AUTOMAS WEBROOT SECURITY\n'
    webroot_rules
    printf '# END AUTOMAS WEBROOT SECURITY\n'
  } >>"$tmp"
  chown root:root "$tmp"; chmod 0644 "$tmp"
  mv -f "$tmp" "$ht"
  chown root:root "$ht"
  chmod 0644 "$ht"
  tmp="$(mktemp "$APACHE_CONF_DIR/.automas-webroot.XXXXXXXX")"
  {
    echo '# Automas managed webroot security'
    echo '<DirectoryMatch "^/var/www/html(/|$)">'
    webroot_rules
    echo '</DirectoryMatch>'
    echo '<DirectoryMatch "^/var/www/html/(configs|cache|templates_c|var|(?:.*/)?\\.git|(?:.*/)?\\.svn)(/|$)">'
    echo '    Require all denied'
    echo '</DirectoryMatch>'
    echo '<DirectoryMatch "^/var/www/html/themes(/|$)">'
    echo '    <FilesMatch "(?i)^(branding\\.(php|conf)|generate-branding\\.php|themesetup\\.php)$">'
    echo '        Require all denied'
    echo '    </FilesMatch>'
    echo '</DirectoryMatch>'
    echo '<DirectoryMatch "^/var/www/html/(images|libs|libs/js|phones|restiapp|restiapps|rest_phone|rest_phones|digium_phone|digium_phones|digiums|themes/[^/]+/(images|css|fonts|js)|[^/]+/assets|admin/assets)(/|$)">'
    echo '    <FilesMatch "(?i)\\.(php[0-9]*|phtml|phar)(\\.|$)">'
    echo '        Require all denied'
    echo '    </FilesMatch>'
    echo '</DirectoryMatch>'
    echo '<DirectoryMatch "^/var/www/html/captures(/|$)">'
    echo '    <FilesMatch "(?i)\\.(pcap|cap|raw|tar|tgz|gz|zip|sql|log)$">'
    echo '        Require all denied'
    echo '    </FilesMatch>'
    echo '</DirectoryMatch>'
  } >"$tmp"
  chown root:root "$tmp"; chmod 0644 "$tmp"
  mv -f "$tmp" "$conf"
  if command -v restorecon >/dev/null 2>&1; then restorecon "$ht" "$conf" >/dev/null 2>&1 || true; fi
  if [[ "$APACHE_CONF_DIR" == /etc/apache2/conf-available ]] && command -v a2enconf >/dev/null 2>&1; then
    a2enconf zz-automasapi-webroot >/dev/null 2>&1 || true
  fi
  local ok=1 i
  rm -f -- "$STATE_DIR/webroot-security-verified"
  if webroot_reload; then
    for i in "${!origins[@]}"; do
      webroot_verify "${origins[$i]}" "${probe##*/}" "${baseline[$i]}" || ok=0
    done
  else
    ok=0
  fi
  rm -rf -- "$probe"
  if [[ "$ok" != 1 ]]; then
    restore_webroot_hardening "$work"
    rm -rf -- "$work"
    die "Web-root security verification failed; previous Apache and .htaccess rules restored"
  fi
  printf '%s\n' "$work" >"${STATE_DIR}/webroot-recovery-dir"
  date -Is >"$STATE_DIR/webroot-security-verified"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$ht" "$conf" >"${STATE_DIR}/webroot-integrity.sha256"
    chmod 0600 "${STATE_DIR}/webroot-integrity.sha256"
  fi
  log "PASS  Web-root protection: private files and directory index denied; GUI and public CSS reachable"
}

# Scan only; never execute or include suspicious PHP. Confirmed signatures are
# quarantined. Generic indicators are reported and left in place.
scan_file_sha256() {
  local file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum <"$file" | awk '{print $1}'
  else
    shasum -a 256 <"$file" | awk '{print $1}'
  fi
}

scan_file_is_candidate() {
  local file="$1" size
  [[ -f "$file" && ! -L "$file" ]] || return 1
  case "${file,,}" in
    *.sh|*.bash|*.md|*.txt|*.json|*.css|*.js|*.map) return 1 ;;
    *.php|*.php.*|*.phtml|*.phtml.*|*.phar|*.phar.*|*.inc) return 0 ;;
  esac
  size="$(stat -c '%s' "$file" 2>/dev/null || echo 0)"
  [[ "$size" =~ ^[0-9]+$ ]] || size=0
  if [[ "$size" -le 262144 ]]; then
    grep -aEq '<\?(php|=)' "$file" && return 0
  else
    head -c 8192 "$file" 2>/dev/null | grep -aEq '<\?(php|=)' && return 0
  fi
  return 1
}

scan_file_confirmed_malicious() {
  local file="$1" hash="$2"
  case "$hash" in
    7f96b8d59cb8657d2bdcfe5300db58d12da89026fc59452a217ee97e07918b75|2041df6b13657a31b680045fc45c8546ace7c61ef0a605d8decac6db03843586)
      return 0
      ;;
  esac
  if grep -aFq 'QlcdGuDwHoJRx6DaYkdotaj1' "$file" && grep -aEq 'eval[[:space:]]*(/\*[^*]*\*/[[:space:]]*)?\([[:space:]]*base64_decode' "$file"; then
    return 0
  fi
  if grep -aFq 'Emad__Was__Here' "$file" && grep -aEq '(system|shell_exec|passthru|exec|popen|proc_open)[[:space:]]*\([[:space:]]*\$_(REQUEST|GET|POST|COOKIE)' "$file"; then
    return 0
  fi
  if grep -aEq 'FilesMan|c99shell|r57shell|b374k|WSO Shell|WSOshell' "$file"; then
    return 0
  fi
  return 1
}

scan_file_suspicious() {
  local file="$1" base
  base="$(basename "$file")"
  case "${base,,}" in
    atob.php|ajax.php|h.php|some.php) return 0 ;;
  esac
  if grep -aEiq 'eval[[:space:]]*(/\*[^*]*\*/[[:space:]]*)?\(|assert[[:space:]]*\(|create_function[[:space:]]*\(' "$file" \
    && grep -aEiq 'base64_decode|gzinflate|gzuncompress|str_rot13|gzdecode' "$file" \
    && grep -aEiq '\$_(POST|GET|REQUEST|COOKIE)' "$file"; then
    return 0
  fi
  if grep -aEiq 'eval[[:space:]]*(/\*[^*]*\*/[[:space:]]*)?\([[:space:]]*base64_decode|(system|shell_exec|passthru|exec|popen|proc_open)[[:space:]]*\([[:space:]]*\$_(REQUEST|GET|POST|COOKIE)|NewQbx|lookii|QlcdGuDwHoJRx6DaYkdotaj1|Emad__Was__Here' "$file"; then
    return 0
  fi
  if grep -aEiq '\$_SESSION[[:space:]]*\[[[:space:]]*['\''"]issabel_user['\''"][[:space:]]*\][[:space:]]*=[[:space:]]*\$_(GET|POST|REQUEST|COOKIE)' "$file" \
    && ! grep -aEiq 'authenticateUser|issabel_pass' "$file"; then
    return 0
  fi
  if grep -aEiq 'session_name[[:space:]]*\([[:space:]]*['\''"]elastixSession' "$file" \
    && grep -aEiq '(system|shell_exec|passthru|exec|popen|proc_open)[[:space:]]*\([[:space:]]*\$_(REQUEST|GET|POST|COOKIE)' "$file"; then
    return 0
  fi
  case "${file,,}" in
    */images/*.php|*/css/*.php|*/js/*.php|*/fonts/*.php|*/assets/*.php) return 0 ;;
    */restiapp/*.php|*/restiapps/*.php|*/rest_phone/*.php|*/rest_phones/*.php) return 0 ;;
    */digium_phone/*.php|*/digium_phones/*.php|*/digiums/*.php|*/phones/*.php) return 0 ;;
  esac
  return 1
}

scan_webshells() {
  local mode="${1:-report}" file hash rel dest batch report candidates confirmed=0 suspicious=0
  local root
  [[ ! -L "$RUNTIME_ROOT" && ! -L "$QUARANTINE_ROOT" && ! -L "$STATE_DIR" ]] || die "Unsafe quarantine/state directory"
  chown root:"$WEB_GROUP" "$RUNTIME_ROOT" >/dev/null 2>&1 || true
  chmod 0750 "$RUNTIME_ROOT" >/dev/null 2>&1 || true
  install -d -m 0700 -o root -g root "$QUARANTINE_ROOT" "$STATE_DIR"
  report="$(mktemp "$STATE_DIR/webshell-scan.XXXXXXXX")"
  batch=''
  candidates="$(mktemp "$STATE_DIR/webshell-candidates.XXXXXXXX")"
  : >"$candidates"
  for root in /var/www/html "$APP_ROOT"; do
    [[ -d "$root" && ! -L "$root" ]] || continue
    find -P "$root" -xdev \( -path "$QUARANTINE_ROOT" -o -path "$NATIVE_THEME_STORE" -o -path "$STATE_DIR" \) -prune -o -type f -print0 >>"$candidates" 2>/dev/null || {
      rm -f -- "$candidates"
      die "Unable to complete webshell file inventory"
    }
  done
  while IFS= read -r -d '' file; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    hash="$(scan_file_sha256 "$file")" || continue
    case "$hash" in
      7f96b8d59cb8657d2bdcfe5300db58d12da89026fc59452a217ee97e07918b75|2041df6b13657a31b680045fc45c8546ace7c61ef0a605d8decac6db03843586)
        ;;
      *)
        scan_file_is_candidate "$file" || continue
        ;;
    esac
    if scan_file_confirmed_malicious "$file" "$hash"; then
      confirmed=$((confirmed+1))
      printf 'CONFIRMED %s %q\n' "$hash" "$file" >>"$report"
      if [[ "$mode" == quarantine ]]; then
        [[ -n "$batch" ]] || batch="$(mktemp -d "$QUARANTINE_ROOT/incident.XXXXXXXX")"
        rel="${file#/}"
        dest="$batch/$rel"
        mkdir -p -- "$(dirname "$dest")"
        stat -- "$file" >>"$report" 2>/dev/null || true
        if [[ -L "$file" ]] || [[ "$(scan_file_sha256 "$file")" != "$hash" ]]; then
          log "WARNING: skipped changed file during quarantine: $file"
          continue
        fi
        mv -- "$file" "$dest" || die "Could not quarantine confirmed webshell: $file"
        chmod 0600 "$dest" 2>/dev/null || true
        chown root:root "$dest" 2>/dev/null || true
        log "Quarantined confirmed webshell: $file"
        printf '%s %s\n' "$(date -Is)" "$file" >>"${LOG_ROOT}/quarantine.log"
      else
        log "CONFIRMED webshell: $file"
      fi
    elif scan_file_suspicious "$file"; then
      suspicious=$((suspicious+1))
      printf 'REVIEW %s %q\n' "$hash" "$file" >>"$report"
      log "WARNING: suspicious PHP; left in place pending review: $file"
    fi
  done <"$candidates"
  rm -f -- "$candidates"
  printf 'confirmed=%s review=%s mode=%s time=%s\n' "$confirmed" "$suspicious" "$mode" "$(date -Is)" >>"$report"
  cp -- "$report" "$STATE_DIR/webshell-scan.latest"
  chmod 0600 "$STATE_DIR/webshell-scan.latest" "$report" 2>/dev/null || true
  log "Webshell scan: $confirmed confirmed, $suspicious require review; report $report"
  if [[ "$confirmed" -gt 0 || "$suspicious" -gt 0 ]]; then
    log "WARNING: compromise indicators remain possible. Quarantine is not proof of eradication; review persistence, credentials, and unexpected files."
  fi
}

quarantine_malicious_atob() {
  scan_webshells quarantine
}

persistence_ioc_match() {
  local file="$1"
  [[ -f "$file" && ! -L "$file" ]] || return 1
  grep -aEq '164\.163\.210\.178|postroot\.sh|/r/update\.sh|Emad__Was__Here' "$file"
}

quarantine_persistence_file() {
  local file="$1" batch dest rel
  [[ -f "$file" && ! -L "$file" ]] || return 0
  batch="$(mktemp -d "$QUARANTINE_ROOT/persist.XXXXXXXX")"
  rel="${file#/}"
  dest="$batch/$rel"
  mkdir -p -- "$(dirname "$dest")"
  mv -- "$file" "$dest" || die "Could not quarantine persistence file: $file"
  chmod 0600 "$dest" 2>/dev/null || true
  chown root:root "$dest" 2>/dev/null || true
  log "Quarantined persistence artifact: $file"
}

filter_persistence_lines() {
  local src="$1" tmp real
  [[ -e "$src" ]] || return 0
  real="$(readlink -f "$src" 2>/dev/null || printf '%s\n' "$src")"
  [[ -f "$real" && ! -L "$real" ]] || return 0
  tmp="$(mktemp)"
  grep -aEv '164\.163\.210\.178|postroot\.sh|/r/update\.sh|cmd\.txt\|php' "$real" >"$tmp" || true
  if ! cmp -s "$real" "$tmp"; then
    cat "$tmp" >"$real"
    log "Removed known compromise persistence from $real"
  fi
  rm -f -- "$tmp"
}

scan_persistence() {
  local user tmp
  [[ ! -L "$QUARANTINE_ROOT" && ! -L "$STATE_DIR" ]] || die "Unsafe quarantine/state directory"
  install -d -m 0700 -o root -g root "$QUARANTINE_ROOT" "$STATE_DIR"
  if [[ -f /etc/systemd/system/update.service ]] && grep -q '/opt/update.sh' /etc/systemd/system/update.service; then
    systemctl disable --now update.service >/dev/null 2>&1 || true
    quarantine_persistence_file /etc/systemd/system/update.service
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi
  if persistence_ioc_match /opt/update.sh; then
    quarantine_persistence_file /opt/update.sh
  fi
  filter_persistence_lines /etc/rc.local
  filter_persistence_lines /etc/rc.d/rc.local
  for user in root asterisk; do
    tmp="$(mktemp)"
    if crontab -u "$user" -l >"$tmp" 2>/dev/null; then
      if grep -aEq '164\.163\.210\.178|postroot\.sh|/r/update\.sh|cmd\.txt\|php' "$tmp"; then
        if grep -aEv '164\.163\.210\.178|postroot\.sh|/r/update\.sh|cmd\.txt\|php' "$tmp" | crontab -u "$user" -; then
          :
        else
          crontab -u "$user" -r >/dev/null 2>&1 || true
        fi
        log "Removed known compromise cron entries for $user"
      fi
    fi
    rm -f -- "$tmp"
  done
  pkill -f '/opt/update.sh' >/dev/null 2>&1 || true
  pkill -f '164\.163\.210\.178' >/dev/null 2>&1 || true
  if [[ -f /etc/rc.local ]] && grep -aEq '164\.163\.210\.178|postroot\.sh' /etc/rc.local; then
    log "WARNING: rc.local still contains compromise persistence"
  elif crontab -l 2>/dev/null | grep -aEq '164\.163\.210\.178|postroot\.sh'; then
    log "WARNING: root crontab still contains compromise persistence"
  else
    log "Persistence scan: known campaign cron/rc/systemd artifacts are absent"
  fi
  log "WARNING: persistence cleanup is not proof of eradication; review credentials, users, and unexpected services."
}

preserve_security_evidence() {
  local dest stamp
  stamp="$(date +%Y%m%d%H%M%S)"
  dest="${QUARANTINE_ROOT}/evidence-${stamp}"
  install -d -m 0700 -o root -g root "$dest"
  for src in /etc/passwd /etc/shadow /root/.ssh/authorized_keys /etc/rc.local /etc/rc.d/rc.local; do
    [[ -f "$src" && ! -L "$src" ]] || continue
    cp -a "$src" "$dest/$(basename "$src")" 2>/dev/null || true
  done
  crontab -l >"$dest/root.crontab" 2>/dev/null || true
  crontab -u asterisk -l >"$dest/asterisk.crontab" 2>/dev/null || true
  chmod -R go-rwx "$dest" 2>/dev/null || true
  printf '%s\n' "$dest" >"${STATE_DIR}/last_evidence"
  find "$QUARANTINE_ROOT" -maxdepth 1 -type d -name 'evidence-*' -printf '%T@ %p\n' 2>/dev/null \
    | sort -nr | awk 'NR>3 {print $2}' | while read -r old; do
      [[ -n "$old" ]] && rm -rf -- "$old"
    done
  log "Preserved host evidence under $dest"
}

write_integrity_baseline() {
  local out="${STATE_DIR}/integrity.baseline"
  mkdir -p "$STATE_DIR"
  if declare -F trusted_baseline_allowed >/dev/null 2>&1 && ! trusted_baseline_allowed; then
    rm -f "${STATE_DIR}/integrity.trusted"
    log "Skipping trusted application integrity baseline without verified clean recovery"
    return 0
  fi
  find "$APP_ROOT" "$PUBLIC_ROOT" -xdev -type f ! -path '*/.git/*' -exec sha256sum {} + 2>/dev/null | sort >"$out" || true
  chmod 0600 "$out"
  log "Wrote application integrity baseline"
}

compare_integrity_baseline() {
  local baseline="${STATE_DIR}/integrity.baseline" current changed=0
  [[ -f "$baseline" ]] || { log "INFO  integrity baseline not yet recorded"; return 0; }
  current="$(mktemp "$STATE_DIR/integrity.now.XXXXXXXX")"
  find "$APP_ROOT" "$PUBLIC_ROOT" -xdev -type f ! -path '*/.git/*' -exec sha256sum {} + 2>/dev/null | sort >"$current" || true
  if ! cmp -s "$baseline" "$current"; then
    changed=1
    log "WARNING: application integrity baseline changed; review ${LOG_ROOT}/incident-report.txt"
    diff -u "$baseline" "$current" >"${STATE_DIR}/integrity.diff" 2>/dev/null || true
    chmod 0600 "${STATE_DIR}/integrity.diff" 2>/dev/null || true
  else
    log "Integrity baseline matches current application files"
  fi
  rm -f -- "$current"
  return 0
}

configure_auditd_watches() {
  local src=""
  [[ -d /etc/audit/rules.d ]] || { log "INFO  auditd rules directory absent; skipping path watches"; return 0; }
  for src in "${PKG_DIR:-}/config/audit/automasapi.rules" \
             "${SHARE_ROOT}/config/audit/automasapi.rules"; do
    [[ -f "$src" ]] && break
    src=""
  done
  [[ -n "$src" && -f "$src" ]] || { log "WARNING: audit rules template missing"; return 0; }
  cp -a "$src" /etc/audit/rules.d/automasapi.rules
  chmod 0640 /etc/audit/rules.d/automasapi.rules
  if command -v augenrules >/dev/null 2>&1; then
    augenrules --load >/dev/null 2>&1 || true
  elif command -v auditctl >/dev/null 2>&1; then
    auditctl -R /etc/audit/rules.d/automasapi.rules >/dev/null 2>&1 || true
  fi
  log "Configured auditd watches for web-root, API, cron and SSH key paths"
}

configure_security_monitor() {
  local pkg="${1:-}" svc timer
  command -v systemctl >/dev/null 2>&1 || return 0
  svc="${pkg}/config/systemd/automasapi-security.service"
  timer="${pkg}/config/systemd/automasapi-security.timer"
  [[ -f "$svc" ]] || svc="${SHARE_ROOT}/config/systemd/automasapi-security.service"
  [[ -f "$timer" ]] || timer="${SHARE_ROOT}/config/systemd/automasapi-security.timer"
  [[ -f "$svc" && -f "$timer" ]] || { log "WARNING: security monitor units missing"; return 0; }
  cp -a "$svc" /etc/systemd/system/automasapi-security.service
  cp -a "$timer" /etc/systemd/system/automasapi-security.timer
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable --now automasapi-security.timer >/dev/null 2>&1 || true
  log "Enabled automasapi-security.timer with a 15-minute monitor timeout"
}

audit_asterisk_exposure() {
  local live bind
  live="$(awk 'BEGIN{IGNORECASE=1} $1 !~ /^;/ && $1=="live_dangerously" {print $3}' /etc/asterisk/asterisk.conf 2>/dev/null | tail -n1)"
  if [[ "${live,,}" == "yes" || "${live,,}" == "true" || "${live,,}" == "1" ]]; then
    log "WARNING: Asterisk live_dangerously is enabled"
  else
    log "Asterisk live_dangerously is disabled or unset"
  fi
  bind="$(conf_first_value /etc/asterisk/manager.conf bindaddr)"
  if [[ "$bind" == "0.0.0.0" || "$bind" == "::" || -z "$bind" ]]; then
    log "WARNING: AMI bindaddr is ${bind:-unset}; restriction requires explicit approval and was not changed"
  else
    log "AMI bindaddr is $bind"
  fi
}

audit_filesystem_security() {
  local report="$1" file owner
  log "Auditing writable application code, unowned PHP and package drift"
  while IFS= read -r -d '' file; do
    owner="$(stat -c '%U:%G %a' "$file" 2>/dev/null || true)"
    printf 'WRITABLE_OR_WEBUSER %s %s\n' "$owner" "$file" >>"$report"
    log "WARNING: application file writable by web/runtime user: $file"
  done < <(find "$APP_ROOT" "$PUBLIC_ROOT" -xdev -type f \( -user "${WEB_USER:-apache}" -o -perm -0002 \) -print0 2>/dev/null)
  while IFS= read -r -d '' file; do
    printf 'UNOWNED_PHP %q\n' "$file" >>"$report"
    log "WARNING: unowned PHP left in place: $file"
  done < <(find /var/www/html -xdev -type f -name '*.php' \( -nouser -o -nogroup \) -print0 2>/dev/null)
  if command -v rpm >/dev/null 2>&1; then
    if command -v timeout >/dev/null 2>&1; then
      timeout --kill-after=5 60 rpm -Va 2>/dev/null | awk '$NF ~ /^\/var\/www\/html\// {print}' | head -n 50 >>"$report" || true
    else
      rpm -Va 2>/dev/null | awk '$NF ~ /^\/var\/www\/html\// {print}' | head -n 50 >>"$report" || true
    fi
  fi
  if find "$APP_ROOT" -maxdepth 0 -user root >/dev/null 2>&1; then
    log "Application code remains root-owned"
  fi
}

audit_accounts_and_keys() {
  local report="$1" user uid shell keys
  while IFS=: read -r user _ uid _ _ _ shell; do
    if [[ "$uid" == 0 && "$user" != root ]]; then
      printf 'UID0 %s %s\n' "$user" "$shell" >>"$report"
      log "WARNING: unexpected UID 0 account remains recorded for review: $user"
    fi
  done </etc/passwd
  keys=/root/.ssh/authorized_keys
  if [[ -f "$keys" ]]; then
    if ! grep -Eq '^(ssh-|ecdsa-|sk-)' "$keys"; then
      printf 'AUTHORIZED_KEYS_UNUSUAL %s\n' "$keys" >>"$report"
      log "WARNING: root authorized_keys does not look like a normal key file; evidence preserved, file not rewritten"
    fi
  fi
}

audit_web_exposure() {
  local report="$1" path code
  for path in /configs/ /captures/ /cache/ /templates_c/ /var/ /libs/ /phones/ \
              /restiapp/ /restiapps/ /rest_phone/ /rest_phones/ \
              /digium_phone/ /digium_phones/ /digiums/ /mail/ /wizard/ /fop2/; do
    code="$(http_status "https://127.0.0.1${path}")"
    printf 'HTTP %s %s\n' "$code" "$path" >>"$report"
  done
}

write_incident_report() {
  local report="${LOG_ROOT}/incident-report.txt"
  mkdir -p "$LOG_ROOT"
  {
    echo "Automas incident report $(date -Is)"
    echo "host=$(hostname 2>/dev/null || echo unknown)"
    echo "version=$(tr -d '[:space:]' <"${APP_ROOT}/VERSION" 2>/dev/null || echo unknown)"
    echo "note=Quarantine and persistence cleanup are not proof that a previously compromised server is clean."
    [[ -f "${STATE_DIR}/webshell-scan.latest" ]] && cat "${STATE_DIR}/webshell-scan.latest"
    [[ -f "${STATE_DIR}/service-ports" ]] && cat "${STATE_DIR}/service-ports"
    [[ -f "${STATE_DIR}/host-audit.latest" ]] && cat "${STATE_DIR}/host-audit.latest"
  } >"$report"
  chmod 0640 "$report"
  chown root:"${WEB_GROUP:-root}" "$report" 2>/dev/null || true
  # Keep the report bounded.
  if [[ "$(wc -c <"$report" 2>/dev/null || echo 0)" -gt 262144 ]]; then
    tail -c 262144 "$report" >"${report}.tmp" && mv -f "${report}.tmp" "$report"
  fi
}

run_host_security_audit() {
  local report
  mkdir -p "$STATE_DIR" "$LOG_ROOT" "$QUARANTINE_ROOT"
  report="${STATE_DIR}/host-audit.latest"
  : >"$report"
  chmod 0600 "$report"
  record_service_inventory
  audit_asterisk_exposure
  audit_filesystem_security "$report"
  audit_accounts_and_keys "$report"
  audit_web_exposure "$report"
  compare_integrity_baseline
  write_incident_report
  log "Host security audit recorded in $report"
  log "WARNING: remaining host findings require operator review. This server is not declared clean."
}

run_security_monitor() {
  scan_webshells quarantine
  scan_persistence
  if declare -F detect_security_recurrence >/dev/null 2>&1; then
    detect_security_recurrence "${STATE_DIR}/host-audit.latest"
  fi
  run_host_security_audit
}

apply_host_security_controls() {
  local pkg="${1:-}"
  preserve_security_evidence
  configure_auditd_watches
  configure_security_monitor "$pkg"
  if declare -F apply_privilege_security_phase >/dev/null 2>&1; then
    apply_privilege_security_phase
  fi
  run_host_security_audit
  if declare -F trusted_baseline_allowed >/dev/null 2>&1 && ! trusted_baseline_allowed; then
    log "Skipping trusted application integrity baseline without verified clean recovery"
    rm -f "${STATE_DIR}/integrity.trusted"
  elif declare -F host_has_unverified_compromise >/dev/null 2>&1 && host_has_unverified_compromise; then
    log "Skipping trusted application integrity baseline on an unverified host"
  else
    write_integrity_baseline
  fi
  return 0
}

theme_apply_overlay_files() {
  local dest="$1"
  theme_ensure_branding_conf
  theme_migrate_branding_defaults
  theme_apply_modern_css "$dest"
  theme_copy_branding_helpers "$dest"
  theme_apply_managed_assets "$dest" || return 1
  theme_generate_branding "$dest" || return 1
  theme_apply_native_branding "$dest" || return 1
  theme_apply_permissions "$dest"
}

theme_copy_files() {
  local dest themes_dir
  theme_package_dir >/dev/null || die "Automas theme package not found"
  themes_dir="$(detect_issabel_themes_dir)" || die "Issabel themes directory not found"
  dest="${themes_dir}/${THEME_NAME}"
  mkdir -p "$(dirname "$dest")" "$STATE_DIR"
  if [[ -d "$dest" ]] && theme_structure_complete "$dest"; then
    log "Adopting existing ${THEME_NAME} in place"
    theme_apply_overlay_files "$dest" || return 1
    touch "${STATE_DIR}/theme.adopted"
    return 0
  fi
  if [[ -d "$dest" ]] && theme_is_reconstructed "$dest"; then
    log "Replacing incomplete packaged ${THEME_NAME} with the native Issabel theme structure"
  elif [[ -d "$dest" ]]; then
    log "Existing ${THEME_NAME} is incomplete; rebuilding it from the native Issabel theme"
  fi
  if ! theme_clone_native "$dest"; then
    log "WARNING: no complete native Issabel theme was found; Automas theme was not installed"
    return 1
  fi
  rm -f "${STATE_DIR}/theme.adopted"
  theme_apply_overlay_files "$dest" || return 1
}

theme_fetch_login() {
  local url="$1" body_file="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -k -L -sS -o "$body_file" -w '%{http_code}' --max-time 15 "$url" 2>/dev/null || true
    return 0
  fi
  if [[ -n "${PHP_BIN:-}" ]] || PHP_BIN="$(command -v php || true)"; then
    "$PHP_BIN" -r '
      $url = $argv[1];
      $out = $argv[2];
      $ctx = stream_context_create(array(
        "http" => array("timeout" => 15, "ignore_errors" => true, "follow_location" => 1),
        "ssl" => array("verify_peer" => false, "verify_peer_name" => false)
      ));
      $body = @file_get_contents($url, false, $ctx);
      if ($body === false) { $body = ""; }
      file_put_contents($out, $body);
      $code = 0;
      if (!empty($http_response_header[0]) && preg_match("/\\s(\\d{3})\\s/", $http_response_header[0], $m)) {
        $code = $m[1];
      }
      echo $code;
    ' "$url" "$body_file" 2>/dev/null || true
    return 0
  fi
  echo "000"
}

theme_asset_file_ok() {
  local file="$1"
  [[ -f "$file" && -s "$file" ]] || return 1
  if grep -aqiE '<html|<!DOCTYPE' "$file" 2>/dev/null; then
    return 1
  fi
  return 0
}

theme_branding_assets_on_disk() {
  local dest="$1" logo_login logo_sidebar favicon
  logo_login="$(theme_branding_value logo_login "images/issabel_logo_mini.png")"
  logo_sidebar="$(theme_branding_value logo_sidebar "images/issabel_logo_mini2.png")"
  favicon="$(theme_branding_value favicon "favicon.ico")"
  theme_asset_file_ok "${dest}/${logo_login#/}" || theme_asset_file_ok "${dest}/images/issabel_logo_mini.png" || return 1
  theme_asset_file_ok "${dest}/${logo_sidebar#/}" || theme_asset_file_ok "${dest}/images/issabel_logo_mini2.png" || return 1
  theme_asset_file_ok "${dest}/${favicon#/}" || theme_asset_file_ok "${dest}/favicon.ico" || return 1
  return 0
}

theme_fetch_asset_ok() {
  local url="$1" body_file="$2" code
  : >"$body_file"
  code="$(theme_fetch_login "$url" "$body_file")"
  [[ "$code" == "200" ]] || return 1
  theme_asset_file_ok "$body_file"
}

theme_branding_rendered_ok() {
  local body_file="$1" company product logo_login logo_sidebar favicon asset_file url base themes_dir dest
  company="$(theme_branding_value company_name "Automas Technologies")"
  product="$(theme_branding_value product_name "Automas PBX")"
  logo_login="$(theme_branding_value logo_login "images/issabel_logo_mini.png")"
  logo_sidebar="$(theme_branding_value logo_sidebar "images/issabel_logo_mini2.png")"
  favicon="$(theme_branding_value favicon "favicon.ico")"
  themes_dir="$(detect_issabel_themes_dir || true)"
  dest="${themes_dir}/${THEME_NAME}"
  theme_branding_assets_on_disk "$dest" || return 1
  grep -Fq "$company" "$body_file" || return 1
  grep -Fq "$product" "$body_file" || return 1
  grep -Fq "$logo_login" "$body_file" || grep -Fq "$(basename "$logo_login")" "$body_file" || return 1
  grep -Fq "$favicon" "$body_file" || grep -Fq "$(basename "$favicon")" "$body_file" || return 1
  grep -Eq '\{(\$AUTOMAS_|include file=)' "$body_file" && return 1
  grep -Fq 'Issabel Admin' "$body_file" && return 1
  asset_file="$(mktemp)"
  for base in "http://127.0.0.1" "https://127.0.0.1" "http://localhost" "https://localhost"; do
    url="${base}/themes/${THEME_NAME}/${logo_login#/}"
    if theme_fetch_asset_ok "$url" "$asset_file"; then
      url="${base}/themes/${THEME_NAME}/${logo_sidebar#/}"
      if theme_fetch_asset_ok "$url" "$asset_file"; then
        url="${base}/themes/${THEME_NAME}/${favicon#/}"
        if theme_fetch_asset_ok "$url" "$asset_file"; then
          rm -f "$asset_file"
          return 0
        fi
      fi
    fi
  done
  rm -f "$asset_file"
  return 1
}

theme_login_page_ok() {
  local url code body_file saw_server_error=0
  body_file="$(mktemp)"
  for url in \
    "http://127.0.0.1/index.php" \
    "https://127.0.0.1/index.php" \
    "http://localhost/index.php" \
    "https://localhost/index.php"
  do
    : >"$body_file"
    code="$(theme_fetch_login "$url" "$body_file")"
    if [[ "$code" == "500" ]]; then
      saw_server_error=1
      continue
    fi
    if [[ "$code" == "200" || "$code" == "301" || "$code" == "302" ]]; then
      if grep -Eq 'name=["'\'']input_pass["'\'']|name=["'\'']input_user["'\'']|name=["'\'']submit_login["'\'']' "$body_file"; then
        if theme_branding_rendered_ok "$body_file"; then
          rm -f "$body_file"
          return 0
        fi
      fi
    fi
  done
  rm -f "$body_file"
  [[ "$saw_server_error" -eq 0 ]] || return 1
  return 1
}

theme_recover_failed_activation() {
  local previous native
  previous=""
  [[ -f "${STATE_DIR}/theme.previous" ]] && previous="$(tr -d '[:space:]' <"${STATE_DIR}/theme.previous")"
  if [[ -z "$previous" || "$previous" == "$THEME_NAME" ]]; then
    native="$(theme_detect_native_dir || true)"
    previous="$(basename "${native:-tenant}")"
  fi
  [[ -n "$previous" ]] || previous="tenant"
  theme_restore_archived_native "$previous" || true
  set_issabel_theme "$previous"
  theme_clear_caches
  theme_favicon_remove_conf
  log "WARNING: restored Issabel theme ${previous} after Automas theme login validation failed"
}

theme_record_previous() {
  local current
  mkdir -p "$STATE_DIR" "$BACKUP_ROOT"
  current="$(current_issabel_theme)"
  if [[ "$current" != "$THEME_NAME" ]]; then
    printf '%s\n' "$current" >"${STATE_DIR}/theme.previous"
  elif [[ ! -f "${STATE_DIR}/theme.previous" ]]; then
    printf '%s\n' "tenant" >"${STATE_DIR}/theme.previous"
  fi
}

theme_install() {
  local themes_dir dest current
  detect_issabel_themes_dir >/dev/null || die "Unable to detect Issabel themes directory"
  themes_dir="$(detect_issabel_themes_dir)"
  current="$(current_issabel_theme)"
  mkdir -p "$STATE_DIR"
  touch "${STATE_DIR}/theme.managed"
  THEME_ACTIVATE=1
  theme_record_previous
  theme_archive_native || log "WARNING: native theme archive is not yet available"
  if ! theme_copy_files; then
    log "WARNING: Automas theme install skipped; existing Issabel theme ${current} was preserved"
    return 0
  fi
  dest="${themes_dir}/${THEME_NAME}"
  set_issabel_theme "$THEME_NAME"
  theme_clear_caches
  mkdir -p "$STATE_DIR"
  touch "${STATE_DIR}/theme.managed"
  printf '%s\n' "$themes_dir" >"${STATE_DIR}/theme.dir"
  if ! theme_login_page_ok; then
    theme_recover_failed_activation
    return 0
  fi
  theme_finalize_activation
  log "Activated theme ${THEME_NAME} in ${dest} (previous: ${current})"
}

theme_update() {
  local themes_dir current dest
  themes_dir="$(detect_issabel_themes_dir)" || die "Unable to detect Issabel themes directory"
  current="$(current_issabel_theme)"
  dest="${themes_dir}/${THEME_NAME}"
  [[ -d "$dest" ]] || die "Automas theme directory is not installed"
  mkdir -p "$STATE_DIR"
  touch "${STATE_DIR}/theme.managed"
  theme_archive_native || log "WARNING: native theme archive is not yet available"
  if ! theme_copy_files; then
    log "WARNING: Automas theme update skipped; existing Issabel theme ${current} was preserved"
    return 0
  fi
  if [[ "$current" == "$THEME_NAME" ]]; then
    set_issabel_theme "$THEME_NAME"
    theme_clear_caches
    if ! theme_login_page_ok; then
      theme_recover_failed_activation
      return 0
    fi
    theme_finalize_activation
  else
    log "Preserving current Issabel theme preference: ${current}"
    theme_clear_caches
  fi
  mkdir -p "$STATE_DIR"
  touch "${STATE_DIR}/theme.managed"
  log "Updated managed theme styling in ${dest}; login templates and existing credentials were preserved"
}

theme_status() {
  local themes_dir current previous managed="no" installed="no" adopted="no" stylesheets="" version="" dest=""
  themes_dir="$(detect_issabel_themes_dir || true)"
  current="$(current_issabel_theme)"
  previous="none"
  [[ -f "${STATE_DIR}/theme.previous" ]] && previous="$(tr -d '[:space:]' <"${STATE_DIR}/theme.previous")"
  [[ -f "${STATE_DIR}/theme.managed" ]] && managed="yes"
  [[ -f "${STATE_DIR}/theme.adopted" ]] && adopted="yes"
  dest="${themes_dir:+${themes_dir}/${THEME_NAME}}"
  [[ -n "$themes_dir" && -d "$dest" ]] && installed="yes"
  [[ -n "$dest" && -f "${dest}/.automas-theme-version" ]] && version="$(tr -d '[:space:]' <"${dest}/.automas-theme-version")"
  if [[ -n "$dest" && -f "${dest}/_common/index.tpl" ]]; then
    stylesheets="$(grep -Eo 'href="[^"]+\.css[^"]*"' "${dest}/_common/index.tpl" | sed -E 's/^href="//; s/"$//' | tr '\n' ' ')"
  fi
  echo "theme_name:      ${THEME_NAME}"
  echo "themes_dir:      ${themes_dir:-not found}"
  echo "theme_dir:       ${dest:-not found}"
  echo "current_theme:   ${current}"
  echo "previous_theme:  ${previous}"
  echo "issabel_version: $(issabel_version_detected)"
  echo "installed:       ${installed}"
  echo "managed:         ${managed}"
  echo "adopted:         ${adopted}"
  echo "css_version:     ${version:-absent}"
  echo "stylesheets:     ${stylesheets:-unknown}"
  echo "branding_config: ${THEME_CONF}$([[ -f $THEME_CONF ]] && echo ' (present)' || echo ' (absent)')"
  if [[ -n "$dest" && -f "${dest}/css/automas-modern.css" ]]; then
    echo "modern_css:      present"
  else
    echo "modern_css:      absent"
  fi
}

theme_restore() {
  local previous
  [[ -f "${STATE_DIR}/theme.previous" ]] || die "No previous theme recorded"
  previous="$(tr -d '[:space:]' <"${STATE_DIR}/theme.previous")"
  [[ -n "$previous" ]] || previous="tenant"
  theme_restore_archived_native "$previous" || die "Unable to restore native theme ${previous}"
  set_issabel_theme "$previous"
  theme_clear_caches
  rm -f "${STATE_DIR}/theme.managed"
  theme_favicon_remove_conf
  log "Restored Issabel theme ${previous}"
}

theme_cleanup() {
  local confirm="${1:-0}"
  [[ "$confirm" == "1" || -f "${STATE_DIR}/theme.cleanup.approved" ]] \
    || die "Theme cleanup requires operator approval. Re-run with --confirm or create ${STATE_DIR}/theme.cleanup.approved"
  theme_retire_unused_public_themes
}

theme_management_wanted() {
  local themes_dir current
  [[ "${INSTALL_AUTOMAS_THEME:-0}" == "1" ]] && return 0
  [[ -f "${STATE_DIR}/theme.managed" ]] && return 0
  current="$(current_issabel_theme)"
  [[ "$current" == "$THEME_NAME" ]] && return 0
  themes_dir="$(detect_issabel_themes_dir || true)"
  [[ -n "$themes_dir" && -d "${themes_dir}/${THEME_NAME}" && "$current" == "$THEME_NAME" ]]
}

theme_update_if_managed() {
  local themes_dir
  if theme_management_wanted; then
    themes_dir="$(detect_issabel_themes_dir || true)"
    if [[ -n "$themes_dir" && -d "${themes_dir}/${THEME_NAME}" ]]; then
      theme_update
    else
      theme_install
    fi
  fi
}

if [[ -f "$(dirname "${BASH_SOURCE[0]}")/install-security.sh" ]]; then
  # shellcheck disable=SC1091
  source "$(dirname "${BASH_SOURCE[0]}")/install-security.sh"
elif [[ -f "${SHARE_ROOT}/install-security.sh" ]]; then
  # shellcheck disable=SC1091
  source "${SHARE_ROOT}/install-security.sh"
elif [[ -f "${APP_ROOT}/install-security.sh" ]]; then
  # shellcheck disable=SC1091
  source "${APP_ROOT}/install-security.sh"
fi

if [[ -f "$(dirname "${BASH_SOURCE[0]}")/install-ops.sh" ]]; then
  # shellcheck disable=SC1091
  source "$(dirname "${BASH_SOURCE[0]}")/install-ops.sh"
elif [[ -f "${SHARE_ROOT}/install-ops.sh" ]]; then
  # shellcheck disable=SC1091
  source "${SHARE_ROOT}/install-ops.sh"
elif [[ -f "${APP_ROOT}/install-ops.sh" ]]; then
  # shellcheck disable=SC1091
  source "${APP_ROOT}/install-ops.sh"
fi

if [[ -f "$(dirname "${BASH_SOURCE[0]}")/install-hardening.sh" ]]; then
  # shellcheck disable=SC1091
  source "$(dirname "${BASH_SOURCE[0]}")/install-hardening.sh"
elif [[ -f "${SHARE_ROOT}/install-hardening.sh" ]]; then
  # shellcheck disable=SC1091
  source "${SHARE_ROOT}/install-hardening.sh"
elif [[ -f "${APP_ROOT}/install-hardening.sh" ]]; then
  # shellcheck disable=SC1091
  source "${APP_ROOT}/install-hardening.sh"
fi

theme_restore_managed_css() {
  local backup="$1" themes_dir dest
  [[ -f "${backup}/theme-managed-css.tgz" ]] || return 0
  themes_dir="$(detect_issabel_themes_dir || true)"
  [[ -n "$themes_dir" ]] || return 0
  dest="${themes_dir}/${THEME_NAME}"
  [[ -d "$dest" ]] || return 0
  tar -C "$dest" -xzf "${backup}/theme-managed-css.tgz"
  theme_apply_permissions "$dest"
  theme_clear_caches
}
