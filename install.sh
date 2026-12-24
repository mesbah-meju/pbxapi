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
  local rc="${1:-1}"
  log "Install failed (exit ${rc}). Resume: sudo bash ${PKG_DIR}/install.sh"
  log "Rollback remains available: sudo bash ${PKG_DIR}/rollback.sh --latest --confirm"
  exit "$rc"
}

copy_tree() {
  local src="$1" dst="$2"
  if [[ -d "$src" ]]; then
    mkdir -p "$dst"
    cp -a "$src"/. "$dst"/
    return 0
  fi
  [[ -f "$src" ]] || die "Missing source file: ${src}"
  if [[ -d "$dst" && ! -L "$dst" ]]; then
    rm -rf "$dst"
  fi
  mkdir -p "$(dirname "$dst")"
  cp -a "$src" "$dst"
  [[ -f "$dst" && ! -d "$dst" ]] || die "Failed to install file ${dst}"
}

create_dirs() {
  mkdir -p "$APP_ROOT" "$PUBLIC_ROOT" "$CONFIG_ROOT" "$RUNTIME_ROOT/ratelimit" \
           "$LOG_ROOT" "$BACKUP_ROOT" "$STATE_DIR" "$SHARE_ROOT" \
           "$QUARANTINE_ROOT" "$NATIVE_THEME_STORE"
  chown root:"$WEB_GROUP" "$APP_ROOT" "$PUBLIC_ROOT" "$CONFIG_ROOT"
  chown root:"$WEB_GROUP" "$RUNTIME_ROOT" "$LOG_ROOT"
  chown "$WEB_USER:$WEB_GROUP" "$RUNTIME_ROOT/ratelimit"
  chown root:root "$BACKUP_ROOT" "$STATE_DIR" "$QUARANTINE_ROOT" "${RUNTIME_ROOT}/themes" "$NATIVE_THEME_STORE"
  chmod 0755 "$APP_ROOT" "$PUBLIC_ROOT"
  chmod 0750 "$CONFIG_ROOT" "$RUNTIME_ROOT" "$LOG_ROOT"
  chmod 0700 "$BACKUP_ROOT" "$STATE_DIR" "$QUARANTINE_ROOT" "${RUNTIME_ROOT}/themes" "$NATIVE_THEME_STORE"
}

backup_current() {
  local stamp dest
  preserve_original_legacy_backup
  stamp="$(date +%Y%m%d%H%M%S)"
  dest="${BACKUP_ROOT}/preinstall-${stamp}"
  log "Backup ${dest}"
  write_backup "$dest"
  echo "$dest" >"${STATE_DIR}/last_backup"
  prune_backups
}

install_files_ready() {
  [[ -f "${APP_ROOT}/bootstrap.php" && ! -d "${APP_ROOT}/bootstrap.php" ]] || return 1
  [[ -f "${PUBLIC_ROOT}/index.php" && ! -d "${PUBLIC_ROOT}/index.php" ]] || return 1
  [[ -f "${CONFIG_ROOT}/automasapi.conf" ]] || return 1
  return 0
}

repair_broken_deploy() {
  if [[ -d "${APP_ROOT}/bootstrap.php" ]]; then
    log "Removing invalid bootstrap.php directory left by a previous failed copy"
    rm -rf "${APP_ROOT}/bootstrap.php"
    rm -f "${STATE_DIR}/steps/deploy"
  fi
  if [[ -d "${PUBLIC_ROOT}/index.php" ]]; then
    log "Removing invalid public index.php directory left by a previous failed copy"
    rm -rf "${PUBLIC_ROOT}/index.php"
    rm -f "${STATE_DIR}/steps/deploy"
  fi
}

deploy_management_files() {
  mkdir -p "$SHARE_ROOT/migrations" "$SHARE_ROOT/config/fail2ban/filter.d" "$SHARE_ROOT/config/fail2ban/jail.d"
  for helper in install.sh install-lib.sh install-security.sh install-ops.sh install-hardening.sh update.sh upgrade.sh uninstall.sh rollback.sh verify-release.sh; do
    [[ -f "${PKG_DIR}/${helper}" ]] && cp -a "${PKG_DIR}/${helper}" "${SHARE_ROOT}/${helper}"
  done
  cp -a "${PKG_DIR}/VERSION" "${SHARE_ROOT}/VERSION"
  cp -a "${PKG_DIR}/manifest.json" "${SHARE_ROOT}/manifest.json"
  cp -a "${PKG_DIR}/migrations/apply-schema.sh" "${SHARE_ROOT}/migrations/apply-schema.sh"
  [[ -f "${PKG_DIR}/config/fail2ban/filter.d/automasapi.conf" ]] && cp -a "${PKG_DIR}/config/fail2ban/filter.d/automasapi.conf" "${SHARE_ROOT}/config/fail2ban/filter.d/automasapi.conf"
  [[ -f "${PKG_DIR}/config/fail2ban/jail.d/automasapi.local" ]] && cp -a "${PKG_DIR}/config/fail2ban/jail.d/automasapi.local" "${SHARE_ROOT}/config/fail2ban/jail.d/automasapi.local"
  [[ -f "${PKG_DIR}/config/logrotate-automasapi" ]] && cp -a "${PKG_DIR}/config/logrotate-automasapi" "${SHARE_ROOT}/config/logrotate-automasapi"
  mkdir -p "${SHARE_ROOT}/config/audit" "${SHARE_ROOT}/config/systemd"
  [[ -f "${PKG_DIR}/config/audit/automasapi.rules" ]] && cp -a "${PKG_DIR}/config/audit/automasapi.rules" "${SHARE_ROOT}/config/audit/automasapi.rules"
  [[ -f "${PKG_DIR}/config/systemd/automasapi-security.service" ]] && cp -a "${PKG_DIR}/config/systemd/automasapi-security.service" "${SHARE_ROOT}/config/systemd/automasapi-security.service"
  [[ -f "${PKG_DIR}/config/systemd/automasapi-security.timer" ]] && cp -a "${PKG_DIR}/config/systemd/automasapi-security.timer" "${SHARE_ROOT}/config/systemd/automasapi-security.timer"
  [[ -f "${PKG_DIR}/config/theme.conf.example" ]] && mkdir -p "${SHARE_ROOT}/config" && cp -a "${PKG_DIR}/config/theme.conf.example" "${SHARE_ROOT}/config/theme.conf.example"
  if [[ -f "${PKG_DIR}/config/js/automas-jquery-backport.js" ]]; then
    install -D -o root -g root -m 0644 "${PKG_DIR}/config/js/automas-jquery-backport.js" "${SHARE_ROOT}/config/js/automas-jquery-backport.js"
  fi
  if [[ -d "${PKG_DIR}/themes/${THEME_NAME:-automas_issabel}" ]]; then
    mkdir -p "${SHARE_ROOT}/themes"
    rm -rf "${SHARE_ROOT}/themes/${THEME_NAME:-automas_issabel}"
    cp -a "${PKG_DIR}/themes/${THEME_NAME:-automas_issabel}" "${SHARE_ROOT}/themes/${THEME_NAME:-automas_issabel}"
  fi
  install -o root -g root -m 0755 "${PKG_DIR}/bin/automasapi-ctl" "$CTL_PATH"
  if declare -F secure_privileged_installer_files >/dev/null 2>&1; then
    secure_privileged_installer_files
  fi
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
  [[ -f "${PKG_DIR}/BUILD" ]] && cp -a "${PKG_DIR}/BUILD" "${APP_ROOT}/BUILD"
  cp -a "${PKG_DIR}/manifest.json" "${APP_ROOT}/manifest.json"
  cp -a "${PKG_DIR}/install-lib.sh" "${APP_ROOT}/install-lib.sh"
  [[ -f "${PKG_DIR}/install-security.sh" ]] && cp -a "${PKG_DIR}/install-security.sh" "${APP_ROOT}/install-security.sh"
  [[ -f "${PKG_DIR}/install-ops.sh" ]] && cp -a "${PKG_DIR}/install-ops.sh" "${APP_ROOT}/install-ops.sh"
  [[ -f "${PKG_DIR}/install-hardening.sh" ]] && cp -a "${PKG_DIR}/install-hardening.sh" "${APP_ROOT}/install-hardening.sh"
  [[ -f "${PKG_DIR}/rollback.sh" ]] && cp -a "${PKG_DIR}/rollback.sh" "${APP_ROOT}/rollback.sh"

  if [[ "$PUBLIC_NAME" == "pbxapi" && -d "$PUBLIC_ROOT" ]]; then
    # Keep a clean public tree after the original API was backed up.
    find "$PUBLIC_ROOT" -mindepth 1 -maxdepth 1 -exec rm -rf {} \;
    mark_legacy_replaced
  fi
  mkdir -p "${PUBLIC_ROOT}/assets"
  cp -a "${PKG_DIR}/public/index.php" "${PUBLIC_ROOT}/index.php"
  cp -a "${PKG_DIR}/public/index.html" "${PUBLIC_ROOT}/index.html"
  cp -a "${PKG_DIR}/public/.htaccess" "${PUBLIC_ROOT}/.htaccess"
  cp -a "${PKG_DIR}/public/assets/." "${PUBLIC_ROOT}/assets/"

  deploy_management_files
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
  chown root:"$WEB_GROUP" "$RUNTIME_ROOT" "$LOG_ROOT"
  chown -R "$WEB_USER:$WEB_GROUP" "$RUNTIME_ROOT/ratelimit"
  chmod 0750 "$RUNTIME_ROOT" "$RUNTIME_ROOT/ratelimit" "$LOG_ROOT"
  chown root:root "$STATE_DIR" "$BACKUP_ROOT" "$QUARANTINE_ROOT"
  chmod 0700 "$STATE_DIR" "$BACKUP_ROOT" "$QUARANTINE_ROOT"
  printf '%s\n' '<FilesMatch "\.php$">' '  Require all denied' '</FilesMatch>' >"${RUNTIME_ROOT}/.htaccess" || true
  protect_credential_files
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
  config_has_live_placeholders "${CONFIG_ROOT}/automasapi.conf" && die "Placeholders remain in config"
  if [[ "${SECURITY_SCAN_DONE:-0}" != 1 ]]; then
    scan_webshells quarantine
    scan_persistence
  fi
  apply_security_hardening "$PKG_DIR" "${APPLY_FIREWALL:-0}"
  apply_webroot_hardening
  if ! is_activated; then
    write_apache_conf 1
    apache_reload
  fi
  run_health_checks 0 || die "Health checks failed; API was not activated"
  write_apache_conf 0
  apache_reload
  if ! run_health_checks 1; then
    write_apache_conf 1
    apache_reload || true
    if [[ -f "${STATE_DIR}/webroot-recovery-dir" ]]; then
      restore_webroot_hardening "$(tr -d '[:space:]' <"${STATE_DIR}/webroot-recovery-dir")"
    fi
    die "Health checks failed; API was not activated"
  fi
  if [[ -f "${STATE_DIR}/webroot-recovery-dir" ]]; then
    rm -rf -- "$(tr -d '[:space:]' <"${STATE_DIR}/webroot-recovery-dir")"
    rm -f -- "${STATE_DIR}/webroot-recovery-dir"
  fi
  apply_host_security_controls "$PKG_DIR"
  if ! run_health_checks 1; then
    die "Health checks failed after host security controls"
  fi
  mark_step activated
  log "Activated at https://<PBX_DOMAIN>${PUBLIC_URL_PATH}"
}

usage() {
  cat <<EOF
Usage: $0 [--public-name NAME] [--trusted-ip ADDR] [--enable-ip-filter] [--https] [--activate] [--apply-firewall] [--apply-ssh-hardening] [--apply-network-restrictions] [--apply-mariadb-hardening] [--apply-ami-hardening] [--migrate-apache-ips] [--with-automas-theme] [--remove-unused-themes] [--apply-advisory ID] [--skip-package-patching] [--enable-modsecurity-blocking] [--apply-csrf-enforcement] [--remove-external-scripts] [--help]

Fresh install defaults to public URL /pbxapi.
Existing installations keep their current public URL.

  --public-name NAME     Optional public path for a fresh install
  --trusted-ip ADDR      Add an API trusted IPv4/IPv6 address or CIDR (repeatable). API IPs do not grant SSH, AMI, or MariaDB access
  --enable-ip-filter     Enable API IP restrictions after trusted IPs are stored
  --https                Require HTTPS for the API
  --no-https             Do not require HTTPS
  --activate             Re-enable Apache serving after a successful install
  --apply-firewall       Record operator approval for optional disruptive firewall policy
  --apply-ssh-hardening  Disable root SSH and password login after named-admin key access is verified
  --apply-network-restrictions  Record approval for AMI/MariaDB/SSH network restrictions after independent trusted IPs are confirmed
  --apply-mariadb-hardening  Remove unused remote MariaDB root grants after dependency inventory
  --apply-ami-hardening  Bind AMI to localhost when no remote AMI usage is detected
  --migrate-apache-ips   Approve migrating existing Apache API IP restrictions
  --with-automas-theme   Install and activate the optional Automas Issabel theme
  --remove-unused-themes Remove unused Issabel themes after operator approval
  --apply-advisory ID    Approve one security advisory outside the auto-patch list (repeatable). PHP, Asterisk and other PBX runtime packages stay excluded
  --skip-package-patching  Detect security advisories without installing any package this run
  --enable-modsecurity-blocking  Approve ModSecurity blocking when automasapi_modsecurity=on (default stays DetectionOnly)
  --apply-csrf-enforcement  Approve rejecting cross-origin GUI POSTs when automasapi_csrf_origin_check=enforce
  --remove-external-scripts  Approve removing unallowlisted third-party <script src> references from web templates
EOF
}

main() {
  need_root
  mkdir -p "$LOG_ROOT"
  local requested_name=""
  local do_activate=0
  APPLY_FIREWALL=0
  MIGRATE_APACHE_IPS=0
  INSTALL_TRUSTED_IPS=()
  INSTALL_ENABLE_IP_FILTER=0
  INSTALL_REQUIRE_HTTPS=""
  INSTALL_AUTOMAS_THEME=0
  REMOVE_UNUSED_THEMES=0
  HARDENING_SKIP_PATCHING="${HARDENING_SKIP_PATCHING:-0}"
  secure_package_source "$PKG_DIR"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help|-h) usage; exit 0 ;;
      --activate) do_activate=1; shift ;;
      --apply-firewall) APPLY_FIREWALL=1; mkdir -p "$STATE_DIR"; touch "${STATE_DIR}/firewall.approved"; shift ;;
      --apply-ssh-hardening) APPLY_SSH_HARDENING=1; mkdir -p "$STATE_DIR"; touch "${STATE_DIR}/ssh.hardening.approved"; shift ;;
      --apply-network-restrictions) APPLY_NETWORK_RESTRICTIONS=1; mkdir -p "$STATE_DIR"; touch "${STATE_DIR}/network.restrictions.approved"; shift ;;
      --apply-mariadb-hardening) APPLY_MARIADB_HARDENING=1; mkdir -p "$STATE_DIR"; touch "${STATE_DIR}/mariadb.hardening.approved"; shift ;;
      --apply-ami-hardening) APPLY_AMI_HARDENING=1; mkdir -p "$STATE_DIR"; touch "${STATE_DIR}/ami.hardening.approved"; shift ;;
      --migrate-apache-ips) MIGRATE_APACHE_IPS=1; mkdir -p "$STATE_DIR"; touch "${STATE_DIR}/apache.migrate.approved"; shift ;;
      --with-automas-theme) INSTALL_AUTOMAS_THEME=1; shift ;;
      --remove-unused-themes) REMOVE_UNUSED_THEMES=1; mkdir -p "$STATE_DIR"; touch "${STATE_DIR}/theme.cleanup.approved"; shift ;;
      --apply-advisory)
        advisory_id_valid "${2:-}" || die "--apply-advisory requires an advisory ID such as RLSA-2026:121604"
        mkdir -p "${STATE_DIR}/hardening/advisory-approved"
        printf '%s\n' "$2" >"${STATE_DIR}/hardening/advisory-approved/$(advisory_state_name "$2")"
        shift 2
        ;;
      --skip-package-patching) HARDENING_SKIP_PATCHING=1; shift ;;
      --enable-modsecurity-blocking) mkdir -p "$STATE_DIR"; touch "${STATE_DIR}/modsecurity.blocking.approved"; shift ;;
      --apply-csrf-enforcement) mkdir -p "$STATE_DIR"; touch "${STATE_DIR}/csrf.enforce.approved"; shift ;;
      --remove-external-scripts) mkdir -p "$STATE_DIR"; touch "${STATE_DIR}/external-scripts.removal.approved"; shift ;;
      --public-name) requested_name="${2:-}"; shift 2 ;;
      --trusted-ip) INSTALL_TRUSTED_IPS+=("${2:-}"); shift 2 ;;
      --enable-ip-filter) INSTALL_ENABLE_IP_FILTER=1; shift ;;
      --https|--require-https) INSTALL_REQUIRE_HTTPS=1; shift ;;
      --no-https) INSTALL_REQUIRE_HTTPS=0; shift ;;
      *) die "Unknown option: $1" ;;
    esac
  done

  detect_os
  detect_runtime
  prepare_private_state
  acquire_lock
  trap 'on_fail $?' ERR

  detect_os
  install_packages
  detect_runtime
  require_stack
  resolve_public_name "$requested_name"

  repair_broken_deploy

  if [[ "$do_activate" -eq 1 ]]; then
    install_files_ready || die "Activation resume requires a completed deployment. Re-run install.sh to resume the install."
    deploy_management_files
    activate
    apply_optional_theme
    scan_webshells quarantine
    scan_persistence
    cleanup_after_success
    exit 0
  fi

  [[ -f "$MANIFEST" ]] || die "manifest.json missing"
  [[ -f "${PKG_DIR}/bootstrap.php" ]] || die "bootstrap.php missing"
  verify_package_integrity "$PKG_DIR"

  log "Automas API ${VERSION} on ${OS_ID} ${OS_VERSION_ID}; public ${PUBLIC_URL_PATH}"
  create_dirs
  scan_webshells quarantine
  scan_persistence
  SECURITY_SCAN_DONE=1
  preserve_original_legacy_backup
  snapshot_legacy_apache_restrictions

  if ! is_activated && step_done deploy && install_files_ready; then
    log "Resuming previous installation without repeating deployment, credential provisioning or migrations"
    deploy_management_files
    apply_permissions
    snapshot_legacy_apache_restrictions
    migrate_apache_api_restrictions "${MIGRATE_APACHE_IPS:-0}"
    apply_install_security_preferences
    activate
    apply_optional_theme
    scan_webshells quarantine
    scan_persistence
    cleanup_after_success
    exit 0
  fi

  backup_current
  replace_legacy_if_needed
  deploy_files
  migrate_apache_api_restrictions "${MIGRATE_APACHE_IPS:-0}"
  provision_runtime_secrets
  apply_permissions
  provision_api_database
  provision_cdr_maintenance
  provision_cdr_report_account
  bash "${PKG_DIR}/migrations/apply-schema.sh"
  apply_permissions

  mark_step deploy
  mark_step perms
  apply_install_security_preferences
  activate
  apply_optional_theme
  scan_webshells quarantine
  scan_persistence
  cleanup_after_success
}

apply_optional_theme() {
  if [[ "${INSTALL_AUTOMAS_THEME:-0}" == "1" ]]; then
    theme_install
  else
    theme_update_if_managed
  fi
  if [[ "${REMOVE_UNUSED_THEMES:-0}" == "1" ]]; then
    theme_cleanup 1
  fi
}

cleanup_after_success() {
  cleanup_installer_artifacts "$PKG_DIR"
  prune_backups
  if declare -F print_security_change_report >/dev/null 2>&1; then
    print_security_change_report
  fi
  log "Installation complete"
}

main "$@"
