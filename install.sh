#!/usr/bin/env bash
# Automas API installer — automated replacement for Issabel's default PBX API.
set -euo pipefail

PKG_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "${PKG_DIR}/install-lib.sh"

MANIFEST="${PKG_DIR}/manifest.json"
VERSION="$(tr -d '[:space:]' < "${PKG_DIR}/VERSION")"
LOCK_FILE="${STATE_DIR}/install.lock"
LOG_FILE="${LOG_ROOT}/install.log"
die() { echo "ERROR: $*" >&2; exit 1; }
log() {
  mkdir -p "$(dirname "$LOG_FILE")"
  echo "[$(date -Is)] $*" >>"$LOG_FILE"
  echo "$*"
}

need_root() { [[ "$(id -u)" -eq 0 ]] || die "Run as root"; }

acquire_lock() {
  mkdir -p "$STATE_DIR"
  if [[ -f "$LOCK_FILE" ]]; then
    local oldpid
    oldpid="$(cat "$LOCK_FILE" 2>/dev/null || true)"
    if [[ -n "${oldpid}" ]] && kill -0 "$oldpid" 2>/dev/null; then
      die "Another install is running (pid ${oldpid})"
    fi
  fi
  echo $$ >"$LOCK_FILE"
  trap 'rm -f "$LOCK_FILE"' EXIT
}

mark_step() { mkdir -p "$STATE_DIR/steps"; touch "$STATE_DIR/steps/$1"; }
step_done() { [[ -f "$STATE_DIR/steps/$1" ]]; }

on_fail() {
  local rc=$?
  log "Install failed (exit ${rc}). Recovery: sudo bash ${PKG_DIR}/rollback.sh --latest --confirm"
  exit "$rc"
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

create_dirs() {
  mkdir -p "$APP_ROOT" "$PUBLIC_ROOT" "$CONFIG_ROOT" "$RUNTIME_ROOT/ratelimit" \
           "$LOG_ROOT" "$BACKUP_ROOT" "$STATE_DIR" "$SHARE_ROOT"
  chown root:"$WEB_GROUP" "$APP_ROOT" "$PUBLIC_ROOT" "$CONFIG_ROOT"
  chown "$WEB_USER:$WEB_GROUP" "$RUNTIME_ROOT" "$RUNTIME_ROOT/ratelimit" "$LOG_ROOT"
  chown root:root "$BACKUP_ROOT" "$STATE_DIR"
  chmod 0755 "$APP_ROOT" "$PUBLIC_ROOT"
  chmod 0750 "$CONFIG_ROOT" "$RUNTIME_ROOT" "$LOG_ROOT"
  chmod 0700 "$BACKUP_ROOT" "$STATE_DIR"
}

backup_current() {
  local stamp dest
  stamp="$(date +%Y%m%d%H%M%S)"
  dest="${BACKUP_ROOT}/preinstall-${stamp}"
  log "Backup ${dest}"
  write_backup "$dest"
  echo "$dest" >"${STATE_DIR}/last_backup"
  prune_backups
}

replace_legacy_if_needed() {
  if [[ "$PUBLIC_NAME" != "pbxapi" ]]; then
    return 0
  fi
  if [[ -d "$LEGACY_API" ]]; then
    log "Replacing original Issabel PBX API at ${LEGACY_API} after backup"
  fi
}

deploy_files() {
  log "Deploying application"
  copy_tree "${PKG_DIR}/bootstrap.php" "${APP_ROOT}/bootstrap.php"
  copy_tree "${PKG_DIR}/lib" "${APP_ROOT}/lib"
  copy_tree "${PKG_DIR}/models" "${APP_ROOT}/models"
  copy_tree "${PKG_DIR}/controllers" "${APP_ROOT}/controllers"
  [[ -f "${PKG_DIR}/Parsedown.php" ]] && cp -a "${PKG_DIR}/Parsedown.php" "${APP_ROOT}/Parsedown.php"
  cp -a "${PKG_DIR}/VERSION" "${APP_ROOT}/VERSION"
  cp -a "${PKG_DIR}/manifest.json" "${APP_ROOT}/manifest.json"
  cp -a "${PKG_DIR}/install-lib.sh" "${APP_ROOT}/install-lib.sh"
  [[ -f "${PKG_DIR}/rollback.sh" ]] && cp -a "${PKG_DIR}/rollback.sh" "${APP_ROOT}/rollback.sh"

  if [[ "$PUBLIC_NAME" == "pbxapi" && -d "$PUBLIC_ROOT" ]]; then
    # Keep a clean public tree after the original API was backed up.
    find "$PUBLIC_ROOT" -mindepth 1 -maxdepth 1 -exec rm -rf {} \;
  fi
  mkdir -p "${PUBLIC_ROOT}/assets"
  cp -a "${PKG_DIR}/public/index.php" "${PUBLIC_ROOT}/index.php"
  cp -a "${PKG_DIR}/public/index.html" "${PUBLIC_ROOT}/index.html"
  cp -a "${PKG_DIR}/public/.htaccess" "${PUBLIC_ROOT}/.htaccess"
  cp -a "${PKG_DIR}/public/assets/." "${PUBLIC_ROOT}/assets/"

  mkdir -p "$SHARE_ROOT/migrations" "$SHARE_ROOT/config/fail2ban/filter.d" "$SHARE_ROOT/config/fail2ban/jail.d"
  for helper in install.sh install-lib.sh update.sh upgrade.sh uninstall.sh rollback.sh verify-release.sh; do
    [[ -f "${PKG_DIR}/${helper}" ]] && cp -a "${PKG_DIR}/${helper}" "${SHARE_ROOT}/${helper}"
  done
  cp -a "${PKG_DIR}/migrations/apply-schema.sh" "${SHARE_ROOT}/migrations/apply-schema.sh"
  [[ -f "${PKG_DIR}/config/fail2ban/filter.d/automasapi.conf" ]] && cp -a "${PKG_DIR}/config/fail2ban/filter.d/automasapi.conf" "${SHARE_ROOT}/config/fail2ban/filter.d/automasapi.conf"
  [[ -f "${PKG_DIR}/config/fail2ban/jail.d/automasapi.local" ]] && cp -a "${PKG_DIR}/config/fail2ban/jail.d/automasapi.local" "${SHARE_ROOT}/config/fail2ban/jail.d/automasapi.local"
  [[ -f "${PKG_DIR}/config/logrotate-automasapi" ]] && cp -a "${PKG_DIR}/config/logrotate-automasapi" "${SHARE_ROOT}/config/logrotate-automasapi"
  install -m 0755 "${PKG_DIR}/bin/automasapi-ctl" "$CTL_PATH"
  cp -a "${PKG_DIR}/bin/automasapi-ctl" "${APP_ROOT}/automasapi-ctl"

  if [[ ! -f "${CONFIG_ROOT}/automasapi.conf" ]]; then
    cp -a "${PKG_DIR}/config/automasapi.conf.example" "${CONFIG_ROOT}/automasapi.conf"
  fi
  ensure_missing_config_keys
  set_config_key "automasapi_public_name" "$PUBLIC_NAME"
  set_config_key "automasapi_public_root" "$PUBLIC_ROOT"
  printf '%s\n' "$PUBLIC_NAME" >"${STATE_DIR}/public_name"
  printf '%s\n' "$PKG_DIR" >"${STATE_DIR}/package_source"
}

apply_permissions() {
  chown -R root:"$WEB_GROUP" "$APP_ROOT"
  find "$APP_ROOT" -type d -exec chmod 0755 {} \;
  find "$APP_ROOT" -type f -exec chmod 0640 {} \;
  chown -R root:"$WEB_GROUP" "$PUBLIC_ROOT"
  find "$PUBLIC_ROOT" -type d -exec chmod 0755 {} \;
  find "$PUBLIC_ROOT" -type f -exec chmod 0644 {} \;
  chown -R root:"$WEB_GROUP" "$CONFIG_ROOT"
  chmod 0750 "$CONFIG_ROOT"
  find "$CONFIG_ROOT" -type f -exec chmod 0640 {} \;
  chown -R "$WEB_USER:$WEB_GROUP" "$RUNTIME_ROOT/ratelimit" "$LOG_ROOT"
  chmod 0750 "$RUNTIME_ROOT/ratelimit" "$LOG_ROOT"
  chown root:root "$STATE_DIR" "$BACKUP_ROOT"
  chmod 0700 "$STATE_DIR" "$BACKUP_ROOT"
  printf '%s\n' '<FilesMatch "\.php$">' '  Require all denied' '</FilesMatch>' >"${RUNTIME_ROOT}/.htaccess" || true
  apply_selinux
}

apply_install_security_preferences() {
  local ip
  if [[ "${#INSTALL_TRUSTED_IPS[@]}" -gt 0 ]]; then
    trusted_ip_add "${INSTALL_TRUSTED_IPS[@]}"
  fi
  if [[ "${INSTALL_ENABLE_IP_FILTER:-0}" == "1" ]]; then
    trusted_ip_enable
  fi
  if [[ "${INSTALL_REQUIRE_HTTPS:-}" == "1" ]]; then
    https_enable
  elif [[ "${INSTALL_REQUIRE_HTTPS:-}" == "0" ]]; then
    https_disable
  fi
}

activate() {
  detect_os
  detect_runtime
  resolve_public_name ""
  [[ -f "${CONFIG_ROOT}/automasapi.conf" ]] || die "Missing config"
  grep -q 'CHANGE_ME' "${CONFIG_ROOT}/automasapi.conf" && die "Placeholders remain in config"
  apply_security_hardening "$PKG_DIR" "${APPLY_FIREWALL:-0}"
  if ! is_activated; then
    write_apache_conf 1
    apache_reload
  fi
  run_health_checks || die "Health checks failed; API was not activated"
  write_apache_conf 0
  apache_reload
  mark_step activated
  cleanup_installer_artifacts "$PKG_DIR"
  prune_backups
  log "Activated at https://<PBX_DOMAIN>${PUBLIC_URL_PATH}"
}

usage() {
  cat <<EOF
Usage: $0 [--public-name NAME] [--trusted-ip ADDR] [--enable-ip-filter] [--https] [--activate] [--apply-firewall] [--help]

Fresh install defaults to public URL /pbxapi.
Existing installations keep their current public URL.

  --public-name NAME     Optional public path for a fresh install
  --trusted-ip ADDR      Add a trusted IPv4/IPv6 address or CIDR (repeatable)
  --enable-ip-filter     Enable API IP restrictions after trusted IPs are stored
  --https                Require HTTPS for the API
  --no-https             Do not require HTTPS
  --activate             Re-enable Apache serving after a successful install
  --apply-firewall       Record operator approval for optional disruptive firewall policy
EOF
}

main() {
  need_root
  mkdir -p "$LOG_ROOT"
  local requested_name=""
  local do_activate=0
  APPLY_FIREWALL=0
  INSTALL_TRUSTED_IPS=()
  INSTALL_ENABLE_IP_FILTER=0
  INSTALL_REQUIRE_HTTPS=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help|-h) usage; exit 0 ;;
      --activate) do_activate=1; shift ;;
      --apply-firewall) APPLY_FIREWALL=1; mkdir -p "$STATE_DIR"; touch "${STATE_DIR}/firewall.approved"; shift ;;
      --public-name) requested_name="${2:-}"; shift 2 ;;
      --trusted-ip) INSTALL_TRUSTED_IPS+=("${2:-}"); shift 2 ;;
      --enable-ip-filter) INSTALL_ENABLE_IP_FILTER=1; shift ;;
      --https|--require-https) INSTALL_REQUIRE_HTTPS=1; shift ;;
      --no-https) INSTALL_REQUIRE_HTTPS=0; shift ;;
      *) die "Unknown option: $1" ;;
    esac
  done

  acquire_lock
  trap on_fail ERR

  detect_os
  install_packages
  detect_runtime
  require_stack
  resolve_public_name "$requested_name"

  if [[ "$do_activate" -eq 1 && -f "${APP_ROOT}/bootstrap.php" && -f "${STATE_DIR}/steps/deploy" ]]; then
    activate
    exit 0
  fi

  [[ -f "$MANIFEST" ]] || die "manifest.json missing"
  [[ -f "${PKG_DIR}/bootstrap.php" ]] || die "bootstrap.php missing"
  verify_package_integrity "$PKG_DIR"

  log "Automas API ${VERSION} on ${OS_ID} ${OS_VERSION_ID}; public ${PUBLIC_URL_PATH}"
  create_dirs
  backup_current
  replace_legacy_if_needed
  deploy_files
  provision_runtime_secrets
  apply_permissions
  provision_api_database
  provision_cdr_maintenance
  bash "${PKG_DIR}/migrations/apply-schema.sh"
  apply_permissions

  mark_step deploy
  mark_step perms
  apply_install_security_preferences
  activate
}

main "$@"
