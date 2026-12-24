# Automas API audit-remediation phase. Sourced after install-ops.sh.
# Verified, reversible controls apply automatically with per-step recovery. Package patching
# outside the allowlist, ModSecurity blocking, CSRF enforcement, external script removal and
# network/AMI restrictions stay approval-gated. PHP, Asterisk and other PBX runtime packages
# are never upgraded here, and active PBX services are never restarted.
# shellcheck shell=bash

HARDENING_DIR="${STATE_DIR}/hardening"
HARDENING_ORIGINALS="${HARDENING_DIR}/originals"
AUTH_AUDIT_LOG="${LOG_ROOT}/auth-audit.log"
AUDIT_SUMMARY_LOG="${LOG_ROOT}/audit-summary.log"
HEADERS_CONF_NAME="zz-automasapi-headers.conf"
MODSEC_CONF_NAME="zz-automasapi-modsecurity.conf"
PHP_SECURITY_INI="/etc/php.d/zz-automasapi-security.ini"
AUDIT_RULES_FILE="/etc/audit/rules.d/automasapi.rules"
FAIL2BAN_SSHD_JAIL="/etc/fail2ban/jail.d/zz-automas-sshd.local"
MODSEC_AUDIT_LOG="/var/log/httpd/modsec_audit.log"
JS_BACKPORT_BEGIN="/* BEGIN AUTOMAS JQUERY SECURITY BACKPORT"
JS_BACKPORT_END="/* END AUTOMAS JQUERY SECURITY BACKPORT"
HEADERS_MARKER="# Automas managed web security headers"
MODSEC_MARKER="# Automas managed ModSecurity (OWASP CRS)"
PHP_INI_MARKER="; Automas managed PHP security settings"
DEFAULT_TRACKED_ADVISORIES="RLSA-2026:121604"
DEFAULT_AUTO_PATCH_PACKAGES="shadow-utils"
PROTECTED_PACKAGE_PATTERNS=(
  'php*' 'asterisk*' 'issabel*' 'elastix*' 'freepbx*' 'fop2*' 'dahdi*' 'libpri*' 'wanpipe*'
  'kernel*' 'kmod-*' 'glibc*' 'systemd*' 'openssh*' 'openssl*' 'httpd*' 'mod_ssl' 'mod_php*'
  'mariadb*' 'MariaDB*' 'mysql*' 'galera*' 'sngrep' 'pjproject*' 'jansson*' 'srtp*' 'libsrtp*'
)

hardening_rename_function() {
  local name="$1"
  if declare -F "$name" >/dev/null 2>&1 && ! declare -F "${name}_prehardening" >/dev/null 2>&1; then
    eval "$(declare -f "$name" | sed "1s/^${name}/${name}_prehardening/")"
  fi
}

for _automas_fn in detect_firewall_backend configure_fail2ban configure_auditd_watches \
  configure_security_monitor apply_host_security_controls run_security_monitor run_health_checks \
  mariadb_port_detected apply_network_restrictions_if_approved apply_ami_bind_if_approved \
  ensure_missing_config_keys write_backup security_status firewall_status print_security_change_report; do
  hardening_rename_function "$_automas_fn"
done
unset _automas_fn

# ---------------------------------------------------------------------------
# Shared helpers
# ---------------------------------------------------------------------------

hardening_setting() {
  local key="$1" default="${2:-}" value=""
  if declare -F read_config_value >/dev/null 2>&1; then
    value="$(read_config_value "$key" 2>/dev/null || true)"
  fi
  if [[ -n "$value" ]]; then
    printf '%s\n' "$value"
  else
    printf '%s\n' "$default"
  fi
}

hardening_enabled() {
  local value
  value="$(hardening_setting "$1" "${2:-0}" | tr '[:upper:]' '[:lower:]')"
  case "$value" in
    1|yes|true|on|enabled) return 0 ;;
  esac
  return 1
}

hardening_approved() {
  [[ -f "${STATE_DIR}/${1}.approved" ]]
}

hardening_disabled() {
  [[ -f "${HARDENING_DIR}/rolled-back" ]]
}

hardening_report() {
  if [[ "${HARDENING_CONTEXT:-install}" == monitor ]]; then
    log "${1}: ${2}${3:+ — $3}"
  else
    security_report "$@"
  fi
  return 0
}

hardening_step() {
  local name="$1"
  shift
  if ! "$@"; then
    hardening_report FAILED "$name" "step reported an error; previous state was kept or restored"
  fi
  return 0
}

hardening_prepare_state() {
  mkdir -p "$HARDENING_DIR" "${HARDENING_ORIGINALS}/files"
  chown root:root "$HARDENING_DIR" "$HARDENING_ORIGINALS" "${HARDENING_ORIGINALS}/files" 2>/dev/null || true
  chmod 0700 "$HARDENING_DIR" "$HARDENING_ORIGINALS" "${HARDENING_ORIGINALS}/files" 2>/dev/null || true
  if [[ ! -f "${HARDENING_ORIGINALS}/manifest" ]]; then
    : >"${HARDENING_ORIGINALS}/manifest"
  fi
  chmod 0600 "${HARDENING_ORIGINALS}/manifest" 2>/dev/null || true
  return 0
}

hardening_template() {
  local rel="$1" dir
  for dir in "${HARDENING_PKG_DIR:-}" "${PKG_DIR:-}" "$SHARE_ROOT" "$APP_ROOT"; do
    if [[ -n "$dir" && -f "${dir}/${rel}" ]]; then
      printf '%s\n' "${dir}/${rel}"
      return 0
    fi
  done
  return 1
}

hardening_key_for_path() {
  printf '%s' "$1" | sed 's#/#__#g'
}

# First-touch copy used by `security hardening rollback`.
hardening_preserve_original() {
  local path="$1" stored
  hardening_prepare_state
  if awk -F'|' -v p="$path" '$2==p {found=1} END {exit found ? 0 : 1}' "${HARDENING_ORIGINALS}/manifest"; then
    return 0
  fi
  if [[ -f "$path" && ! -L "$path" ]]; then
    stored="${HARDENING_ORIGINALS}/files/$(hardening_key_for_path "$path")"
    cp -a "$path" "$stored" || return 1
    printf '1|%s\n' "$path" >>"${HARDENING_ORIGINALS}/manifest"
  else
    printf '0|%s\n' "$path" >>"${HARDENING_ORIGINALS}/manifest"
  fi
  return 0
}

# Per-step snapshot used for immediate recovery when verification fails.
hardening_snapshot_file() {
  local snap="$1" path="$2"
  if [[ -f "$path" && ! -L "$path" ]]; then
    cp -a "$path" "${snap}/$(hardening_key_for_path "$path")" || return 1
    printf '1|%s\n' "$path" >>"${snap}/index"
  else
    printf '0|%s\n' "$path" >>"${snap}/index"
  fi
  return 0
}

hardening_restore_snapshot() {
  local snap="$1" existed path
  [[ -f "${snap}/index" ]] || return 0
  while IFS='|' read -r existed path; do
    [[ -n "$path" ]] || continue
    if [[ "$existed" == 1 ]]; then
      cp -a "${snap}/$(hardening_key_for_path "$path")" "$path" || true
    else
      rm -f -- "$path"
    fi
  done <"${snap}/index"
  return 0
}

hardening_new_snapshot() {
  hardening_prepare_state
  mktemp -d "${HARDENING_DIR}/step.XXXXXX"
}

version_lt() {
  local a="$1" b="$2"
  [[ -n "$a" && -n "$b" && "$a" != "$b" ]] || return 1
  [[ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | awk 'NR==1')" == "$a" ]]
}

version_ge() {
  ! version_lt "$1" "$2"
}

apache_version() {
  [[ -n "${APACHE_BIN:-}" ]] || return 0
  "$APACHE_BIN" -v 2>/dev/null | sed -n 's#^Server version: Apache/\([0-9.]*\).*#\1#p'
}

apache_module_loaded() {
  local mods
  [[ -n "${APACHE_BIN:-}" ]] || return 1
  mods="$("$APACHE_BIN" -M 2>/dev/null || true)"
  grep -q "$1" <<<"$mods"
}

php_version() {
  [[ -n "${PHP_BIN:-}" ]] || return 0
  "$PHP_BIN" -r 'echo PHP_VERSION;' 2>/dev/null || true
}

cap_log_file() {
  local file="$1" max_bytes="$2" size keep
  [[ -f "$file" ]] || return 0
  size="$(stat -c %s "$file" 2>/dev/null || echo 0)"
  if (( size > max_bytes )); then
    keep=$(( max_bytes / 2 ))
    if tail -c "$keep" "$file" >"${file}.automas-cap" 2>/dev/null; then
      # Rewrite in place so writers holding the file open keep the same inode.
      cat "${file}.automas-cap" >"$file" || true
    fi
    rm -f -- "${file}.automas-cap"
  fi
  return 0
}

hardening_log_line() {
  local file="$1" line="$2"
  mkdir -p "$(dirname "$file")"
  printf '%s\n' "$line" >>"$file"
  chmod 0600 "$file" 2>/dev/null || true
  return 0
}

# ---------------------------------------------------------------------------
# Privileged installer file ownership
# ---------------------------------------------------------------------------

privileged_installer_paths() {
  local conf_dir="${APACHE_CONF_DIR:-/etc/httpd/conf.d}" file
  printf '%s\n' "$SHARE_ROOT" "$CTL_PATH" \
    /etc/systemd/system/automasapi-security.service /etc/systemd/system/automasapi-security.timer \
    "$AUDIT_RULES_FILE" /etc/fail2ban/filter.d/automasapi.conf /etc/fail2ban/jail.d/automasapi.local \
    /etc/fail2ban/jail.d/automas-sshd.local "$FAIL2BAN_SSHD_JAIL" /etc/logrotate.d/automasapi \
    "$PHP_SECURITY_INI" "${conf_dir}/${HEADERS_CONF_NAME}" "${conf_dir}/${MODSEC_CONF_NAME}" \
    "${conf_dir}/zz-automasapi-webroot.conf"
  if [[ -n "${APACHE_CONF:-}" ]]; then
    printf '%s\n' "$APACHE_CONF"
  fi
  for file in "$APP_ROOT"/install*.sh "$APP_ROOT"/rollback.sh "$APP_ROOT"/automasapi-ctl; do
    printf '%s\n' "$file"
  done
}

privileged_ownership_offenders() {
  local path
  while IFS= read -r path; do
    [[ -n "$path" && -e "$path" && ! -L "$path" ]] || continue
    find "$path" -xdev ! -type l \( ! -user root -o -perm /022 \) -print 2>/dev/null || true
  done < <(privileged_installer_paths)
  if [[ -d "$STATE_DIR" ]]; then
    find "$STATE_DIR" -maxdepth 0 \( ! -user root -o -perm /077 \) -print 2>/dev/null || true
  fi
  return 0
}

secure_privileged_installer_files() {
  local offenders path count=0 group
  [[ "$(id -u)" -eq 0 ]] || return 0
  offenders="$(privileged_ownership_offenders)"
  [[ -n "$offenders" ]] || return 0
  hardening_prepare_state
  while IFS= read -r path; do
    [[ -n "$path" && -e "$path" && ! -L "$path" ]] || continue
    group=root
    case "$path" in
      "$APP_ROOT"/*) group="${WEB_GROUP:-root}" ;;
    esac
    chown root:"$group" "$path" 2>/dev/null || true
    if [[ "$path" == "$STATE_DIR" ]]; then
      chmod 0700 "$path" 2>/dev/null || true
    else
      chmod go-w "$path" 2>/dev/null || true
    fi
    count=$((count + 1))
  done <<<"$offenders"
  printf '%s\n' "$offenders" | awk 'NR<=200' >"${HARDENING_DIR}/ownership-corrected.latest"
  hardening_report APPLIED "privileged-file-ownership" "${count} root-executed installer path(s) restored to root ownership without group/world write"
  return 0
}

# Release extracts keep the build user's UID. Normalize before anything runs as root.
secure_package_source() {
  local pkg="${1:-}" first
  [[ -n "$pkg" && -d "$pkg" && ! -d "${pkg}/.git" ]] || return 0
  [[ "$(id -u)" -eq 0 ]] || return 0
  first="$(find "$pkg" -xdev ! -type l \( ! -user root -o -perm /022 \) -print 2>/dev/null | awk 'NR==1' || true)"
  [[ -n "$first" ]] || return 0
  chown -R -h root:root "$pkg" 2>/dev/null || true
  chmod -R go-w "$pkg" 2>/dev/null || true
  log "Release files under ${pkg} are now root-owned and not group/world writable before privileged use"
  return 0
}

# ---------------------------------------------------------------------------
# SSH port detection
# ---------------------------------------------------------------------------

sshd_listen_port_awk='
  function emit_listen(a) {
    if (a ~ /^\[.*\]:[0-9]+$/) { sub(/^.*\]:/, "", a); print a }
    else if (a ~ /^[0-9.]+:[0-9]+$/) { sub(/^.*:/, "", a); print a }
    else if (a ~ /^[A-Za-z0-9.-]+:[0-9]+$/ && a !~ /::/) { sub(/^.*:/, "", a); print a }
  }'

sshd_include_files() {
  local cfg=/etc/ssh/sshd_config pattern file
  [[ -f "$cfg" ]] || return 0
  printf '%s\n' "$cfg"
  while IFS= read -r pattern; do
    [[ -n "$pattern" ]] || continue
    [[ "$pattern" == /* ]] || pattern="/etc/ssh/${pattern}"
    for file in $pattern; do
      if [[ -f "$file" ]]; then
        printf '%s\n' "$file"
      fi
    done
  done < <(awk 'tolower($1)=="include" {for (i = 2; i <= NF; i++) print $i}' "$cfg" 2>/dev/null)
}

sshd_config_ports() {
  local file
  while IFS= read -r file; do
    awk "${sshd_listen_port_awk}"'
      tolower($1)=="match" {exit}
      tolower($1)=="port" && $2 ~ /^[0-9]+$/ {print $2}
      tolower($1)=="listenaddress" {emit_listen($2)}' "$file" 2>/dev/null || true
  done < <(sshd_include_files)
}

sshd_effective_ports() {
  local eff
  eff="$(sshd_effective_config 2>/dev/null || true)"
  [[ -n "$eff" ]] || return 1
  awk "${sshd_listen_port_awk}"'
    tolower($1)=="port" && $2 ~ /^[0-9]+$/ {print $2}
    tolower($1)=="listenaddress" {emit_listen($2)}' <<<"$eff"
  return 0
}

sshd_listener_ports() {
  if command -v ss >/dev/null 2>&1; then
    ss -ltnp 2>/dev/null | awk 'NR>1 && /users:\(\("sshd"/ {n = split($4, a, ":"); print a[n]}' || true
  fi
  if command -v systemctl >/dev/null 2>&1 && systemctl is-active sshd.socket >/dev/null 2>&1; then
    systemctl show -p Listen sshd.socket 2>/dev/null | tr ' ' '\n' | sed -nE 's/.*:([0-9]+)$/\1/p' || true
  fi
  return 0
}

detect_ssh_ports() {
  local ports
  ports="$( { sshd_effective_ports || sshd_config_ports; sshd_listener_ports; } 2>/dev/null \
    | awk '$1 ~ /^[0-9]+$/ && $1 + 0 > 0 && $1 + 0 < 65536 {print $1 + 0}' | sort -n | uniq || true)"
  [[ -n "$ports" ]] || ports=22
  printf '%s\n' "$ports"
}

# ---------------------------------------------------------------------------
# Effective firewall backend
# ---------------------------------------------------------------------------

iptables_input_state() {
  local bin="$1" out rules policy
  if ! command -v "$bin" >/dev/null 2>&1; then
    echo "0 absent"
    return 0
  fi
  out="$("$bin" -S INPUT 2>/dev/null || true)"
  if [[ -z "$out" ]]; then
    echo "0 absent"
    return 0
  fi
  rules="$(grep -c '^-A INPUT' <<<"$out" || true)"
  policy="$(awk '$1=="-P" && $2=="INPUT" {print $3; exit}' <<<"$out")"
  printf '%s %s\n' "${rules:-0}" "${policy:-ACCEPT}"
}

nft_native_input_present() {
  local rs
  command -v nft >/dev/null 2>&1 || return 1
  rs="$(nft list ruleset 2>/dev/null || true)"
  [[ -n "$rs" ]] || return 1
  awk '
    $1=="table" {
      managed = ($3=="firewalld" || (($2=="ip" || $2=="ip6") && $3 ~ /^(filter|nat|mangle|raw|security)$/))
    }
    /type filter hook input/ && !managed {found = 1}
    END {exit found ? 0 : 1}' <<<"$rs"
}

firewall_service_active() {
  command -v systemctl >/dev/null 2>&1 || return 1
  systemctl is-active "$1" >/dev/null 2>&1
}

detect_firewall_backend() {
  local bin state rules policy
  if command -v firewall-cmd >/dev/null 2>&1 && [[ "$(firewall-cmd --state 2>/dev/null || true)" == running ]]; then
    echo firewalld
    return 0
  fi
  if firewall_service_active iptables || firewall_service_active ip6tables; then
    echo iptables
    return 0
  fi
  if nft_native_input_present; then
    echo nftables
    return 0
  fi
  for bin in iptables ip6tables; do
    state="$(iptables_input_state "$bin")"
    rules="${state%% *}"
    policy="${state##* }"
    if [[ "$rules" =~ ^[0-9]+$ && "$rules" -gt 0 ]] || [[ "$policy" == DROP || "$policy" == REJECT ]]; then
      echo iptables
      return 0
    fi
  done
  echo none
}

firewall_backend_detail() {
  local v4 v6 variant=legacy fw=inactive native=no
  v4="$(iptables_input_state iptables)"
  v6="$(iptables_input_state ip6tables)"
  if iptables_is_nft_compat; then variant=nf_tables; fi
  if command -v firewall-cmd >/dev/null 2>&1 && [[ "$(firewall-cmd --state 2>/dev/null || true)" == running ]]; then fw=running; fi
  if nft_native_input_present; then native=yes; fi
  printf 'effective=%s firewalld=%s nftables_native_input=%s iptables_variant=%s ipv4_input_rules=%s ipv4_policy=%s ipv6_input_rules=%s ipv6_policy=%s\n' \
    "$(detect_firewall_backend)" "$fw" "$native" "$variant" "${v4%% *}" "${v4##* }" "${v6%% *}" "${v6##* }"
}

# ---------------------------------------------------------------------------
# Fail2ban alignment
# ---------------------------------------------------------------------------

fail2ban_action_for_backend() {
  local candidate
  case "$1" in
    firewalld) set -- firewallcmd-rich-rules firewallcmd-multiport ;;
    nftables) set -- nftables-multiport nftables ;;
    iptables) set -- iptables-multiport ;;
    *) return 1 ;;
  esac
  for candidate in "$@"; do
    if [[ -f "/etc/fail2ban/action.d/${candidate}.conf" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

fail2ban_reload_checked() {
  local help
  command -v fail2ban-client >/dev/null 2>&1 || return 0
  help="$(fail2ban-client -h 2>/dev/null || true)"
  if grep -q -- '--test' <<<"$help" && ! fail2ban-client -t >/dev/null 2>&1; then
    return 1
  fi
  if fail2ban-client ping >/dev/null 2>&1; then
    fail2ban-client reload >/dev/null 2>&1 || return 1
  fi
  return 0
}

sync_fail2ban_ssh_ports() {
  local ports backend action tmp snap
  [[ -d /etc/fail2ban ]] || return 0
  ports="$(detect_ssh_ports | paste -sd, -)"
  [[ -n "$ports" ]] || return 0
  backend="$(detect_firewall_backend)"
  action="$(fail2ban_action_for_backend "$backend" || true)"
  mkdir -p /etc/fail2ban/jail.d
  tmp="$(mktemp /etc/fail2ban/jail.d/.automas-sshd.XXXXXX)"
  {
    echo "# Managed by Automas API. Targets the detected sshd ports with the effective firewall backend."
    echo "[sshd]"
    echo "enabled   = true"
    echo "port      = ${ports}"
    if [[ -n "$action" ]]; then
      echo "banaction = ${action}"
    fi
  } >"$tmp"
  if [[ -f "$FAIL2BAN_SSHD_JAIL" && ! -f /etc/fail2ban/jail.d/automas-sshd.local ]] && cmp -s "$tmp" "$FAIL2BAN_SSHD_JAIL"; then
    rm -f -- "$tmp"
    return 0
  fi
  snap="$(hardening_new_snapshot)"
  hardening_snapshot_file "$snap" "$FAIL2BAN_SSHD_JAIL"
  hardening_snapshot_file "$snap" /etc/fail2ban/jail.d/automas-sshd.local
  hardening_preserve_original "$FAIL2BAN_SSHD_JAIL"
  hardening_preserve_original /etc/fail2ban/jail.d/automas-sshd.local
  chmod 0644 "$tmp"
  chown root:root "$tmp" 2>/dev/null || true
  mv -f -- "$tmp" "$FAIL2BAN_SSHD_JAIL"
  rm -f /etc/fail2ban/jail.d/automas-sshd.local
  if ! fail2ban_reload_checked; then
    hardening_restore_snapshot "$snap"
    fail2ban_reload_checked || true
    rm -rf -- "$snap"
    hardening_report FAILED "fail2ban-ssh-ports" "Fail2ban rejected the sshd jail; previous jail restored"
    return 0
  fi
  rm -rf -- "$snap"
  hardening_report APPLIED "fail2ban-ssh-ports" "port=${ports} backend=${backend} banaction=${action:-default}"
  return 0
}

align_fail2ban_api_jail() {
  local jail=/etc/fail2ban/jail.d/automasapi.local ports
  [[ -f "$jail" ]] || return 0
  if grep -Eq '^[[:space:]]*port[[:space:]]*=' "$jail"; then
    return 0
  fi
  ports="$(detect_http_ports | grep -E '^[0-9]+$' | paste -sd, - || true)"
  [[ -n "$ports" ]] || ports="http,https"
  hardening_preserve_original "$jail"
  sed -i "/^\[automasapi\]/a port     = ${ports}" "$jail"
  if ! fail2ban_reload_checked; then
    sed -i '/^port     = /d' "$jail"
    fail2ban_reload_checked || true
    hardening_report FAILED "fail2ban-api-ports" "port scope rejected by Fail2ban; jail left unchanged"
    return 1
  fi
  hardening_report APPLIED "fail2ban-api-ports" "API bans limited to HTTP(S) ports ${ports}"
  return 0
}

configure_fail2ban() {
  if declare -F configure_fail2ban_prehardening >/dev/null 2>&1; then
    configure_fail2ban_prehardening "$@"
  fi
  align_fail2ban_api_jail || true
  secure_privileged_installer_files
  return 0
}

# ---------------------------------------------------------------------------
# Auditd persistent monitoring
# ---------------------------------------------------------------------------

render_audit_rules() {
  local template="$1" line path perm key real web_uid home
  local -A seen=()
  echo "# Automas API persistent audit rules. Generated by install/update; do not edit."
  echo "# Source template: config/audit/automasapi.rules. Missing paths are skipped."
  while IFS= read -r line; do
    [[ "$line" =~ ^-w[[:space:]]+([^[:space:]]+)[[:space:]]+-p[[:space:]]+([rwxa]+)[[:space:]]+-k[[:space:]]+([A-Za-z0-9_-]+) ]] || continue
    path="${BASH_REMATCH[1]}"
    perm="${BASH_REMATCH[2]}"
    key="${BASH_REMATCH[3]}"
    [[ -e "$path" ]] || continue
    real="$(readlink -f "$path" 2>/dev/null || printf '%s' "$path")"
    [[ -z "${seen[$real]:-}" ]] || continue
    seen[$real]=1
    printf -- '-w %s -p %s -k %s\n' "$real" "$perm" "$key"
  done <"$template"
  if [[ -n "${PUBLIC_ROOT:-}" && -d "$PUBLIC_ROOT" ]]; then
    real="$(readlink -f "$PUBLIC_ROOT" 2>/dev/null || printf '%s' "$PUBLIC_ROOT")"
    if [[ -z "${seen[$real]:-}" ]]; then
      seen[$real]=1
      printf -- '-w %s -p wa -k automasapi-webcode\n' "$real"
    fi
  fi
  while IFS= read -r home; do
    [[ -n "$home" && -d "${home}/.ssh" ]] || continue
    real="$(readlink -f "${home}/.ssh" 2>/dev/null || printf '%s' "${home}/.ssh")"
    [[ -z "${seen[$real]:-}" ]] || continue
    seen[$real]=1
    printf -- '-w %s -p wa -k automasapi-sshkeys\n' "$real"
  done < <(getent passwd 2>/dev/null | awk -F: '($3 >= 1000 && $3 < 60000) || $1=="asterisk" {print $6}' | sort -u)
  web_uid="$(id -u "${WEB_USER:-asterisk}" 2>/dev/null || true)"
  if [[ "$web_uid" =~ ^[0-9]+$ && "$web_uid" -ne 0 && -d /var/www/html ]]; then
    printf -- '-a always,exit -F dir=/var/www/html -F perm=wa -F uid=%s -k automasapi-webcode-webuser\n' "$web_uid"
    if [[ -d "$APP_ROOT" ]]; then
      printf -- '-a always,exit -F dir=%s -F perm=wa -F uid=%s -k automasapi-webcode-webuser\n' "$APP_ROOT" "$web_uid"
    fi
  fi
}

auditd_rules_immutable() {
  local status
  status="$(auditctl -s 2>/dev/null || true)"
  grep -Eq '^enabled[[:space:]]+2' <<<"$status"
}

auditd_loaded_rule_count() {
  local listing
  listing="$(auditctl -l 2>/dev/null || true)"
  grep -c 'automasapi-' <<<"$listing" || true
}

ensure_auditd_running() {
  command -v systemctl >/dev/null 2>&1 || return 0
  if ! systemctl is-enabled auditd >/dev/null 2>&1; then
    systemctl enable auditd >/dev/null 2>&1 || true
  fi
  if ! systemctl is-active auditd >/dev/null 2>&1; then
    # auditd refuses systemctl start on some releases; the service wrapper is the supported path.
    systemctl start auditd >/dev/null 2>&1 || service auditd start >/dev/null 2>&1 || return 1
  fi
  return 0
}

load_audit_rules() {
  if auditd_rules_immutable; then
    return 2
  fi
  if command -v augenrules >/dev/null 2>&1 && augenrules --load >/dev/null 2>&1; then
    return 0
  fi
  auditctl -i -R "$AUDIT_RULES_FILE" >/dev/null 2>&1 || return 1
  return 0
}

configure_auditd_watches() {
  local template tmp expected loaded rc=0
  if hardening_disabled && declare -F configure_auditd_watches_prehardening >/dev/null 2>&1; then
    configure_auditd_watches_prehardening "$@"
    return 0
  fi
  if ! command -v auditctl >/dev/null 2>&1 || [[ ! -d /etc/audit/rules.d ]]; then
    hardening_report PENDING "auditd-persistent" "audit package not installed; install it to enable persistent monitoring"
    return 0
  fi
  template="$(hardening_template config/audit/automasapi.rules || true)"
  if [[ -z "$template" ]]; then
    log "WARNING: audit rules template missing"
    return 0
  fi
  hardening_prepare_state
  tmp="$(mktemp "${HARDENING_DIR}/audit.XXXXXX")"
  render_audit_rules "$template" >"$tmp"
  expected="$(grep -c '^-[wa] ' "$tmp" || true)"
  if ! cmp -s "$tmp" "$AUDIT_RULES_FILE" 2>/dev/null; then
    if ! hardening_preserve_original "$AUDIT_RULES_FILE" || ! install -o root -g root -m 0600 "$tmp" "$AUDIT_RULES_FILE"; then
      rm -f -- "$tmp"
      hardening_report FAILED "auditd-persistent" "could not write ${AUDIT_RULES_FILE}"
      return 0
    fi
    if command -v restorecon >/dev/null 2>&1; then restorecon "$AUDIT_RULES_FILE" >/dev/null 2>&1 || true; fi
  fi
  rm -f -- "$tmp"
  if ! ensure_auditd_running; then
    hardening_report FAILED "auditd-persistent" "auditd could not be started; rules persist for the next boot"
    return 0
  fi
  load_audit_rules || rc=$?
  loaded="$(auditd_loaded_rule_count)"
  printf 'expected=%s loaded=%s checked=%s\n' "$expected" "$loaded" "$(date -Is)" >"${HARDENING_DIR}/auditd.status"
  if [[ "$rc" == 2 ]]; then
    hardening_report PENDING "auditd-persistent" "audit rules are locked (enabled 2); ${expected} rules persist and load at next reboot"
  elif [[ "${loaded:-0}" -ge "${expected:-0}" && "${expected:-0}" -gt 0 ]]; then
    hardening_report APPLIED "auditd-persistent" "${loaded} rules loaded for accounts, sudoers, SSH, cron, systemd, web code and PBX access config"
  else
    hardening_report FAILED "auditd-persistent" "only ${loaded:-0}/${expected} rules loaded; check augenrules output"
  fi
  auditd_config_review
  return 0
}

auditd_config_review() {
  local conf=/etc/audit/auditd.conf value
  [[ -f "$conf" ]] || return 0
  value="$(awk -F= 'tolower($1) ~ /^[[:space:]]*max_log_file_action[[:space:]]*$/ {gsub(/[[:space:]]/, "", $2); print tolower($2)}' "$conf" | tail -n 1)"
  if [[ "$value" == ignore || "$value" == syslog ]]; then
    hardening_report PENDING "auditd-retention" "max_log_file_action=${value} in ${conf}; set ROTATE or KEEP_LOGS to retain audit history"
  fi
  return 0
}

auditd_status_report() {
  local expected loaded
  [[ -f "${HARDENING_DIR}/auditd.status" ]] || return 0
  expected="$(sed -n 's/.*expected=\([0-9]*\).*/\1/p' "${HARDENING_DIR}/auditd.status")"
  loaded="$(auditd_loaded_rule_count)"
  if [[ "${loaded:-0}" -ge "${expected:-1}" ]]; then
    hardening_report APPLIED "auditd-persistent" "${loaded} rules loaded for accounts, sudoers, SSH, cron, systemd, web code and PBX access config"
  elif auditd_rules_immutable; then
    hardening_report PENDING "auditd-persistent" "audit rules are locked (enabled 2); ${expected} rules load at next reboot"
  else
    hardening_report FAILED "auditd-persistent" "only ${loaded:-0}/${expected} rules loaded; run automasapi-ctl security audit"
  fi
  return 0
}

ensure_auditd_monitoring() {
  local expected loaded
  command -v auditctl >/dev/null 2>&1 || return 0
  [[ -f "$AUDIT_RULES_FILE" ]] || { configure_auditd_watches; return 0; }
  ensure_auditd_running || return 0
  expected="$(grep -c '^-[wa] ' "$AUDIT_RULES_FILE" || true)"
  loaded="$(auditd_loaded_rule_count)"
  if [[ "${loaded:-0}" -lt "${expected:-0}" ]] && ! auditd_rules_immutable; then
    log "WARNING: ${loaded:-0}/${expected} Automas audit rules loaded; reloading"
    load_audit_rules || true
  fi
  return 0
}

summarize_audit_events() {
  local ck="${HARDENING_DIR}/ausearch.checkpoint" raw events rc=0 counts alerts=0 warns=0 key uid ok exe name
  command -v ausearch >/dev/null 2>&1 || return 0
  hardening_prepare_state
  raw="$(mktemp "${HARDENING_DIR}/ausearch.XXXXXX")"
  events="$(mktemp "${HARDENING_DIR}/auevents.XXXXXX")"
  if [[ -f "$ck" ]]; then
    run_bounded 120 ausearch --input-logs --checkpoint "$ck" -m SYSCALL,PATH --raw >"$raw" 2>/dev/null || rc=$?
  else
    run_bounded 120 ausearch --input-logs --checkpoint "$ck" -m SYSCALL,PATH --raw -ts today >"$raw" 2>/dev/null || rc=$?
  fi
  if [[ "$rc" == 10 || "$rc" == 11 || "$rc" == 12 ]]; then
    rm -f -- "$ck"
    rc=0
    run_bounded 120 ausearch --input-logs --checkpoint "$ck" -m SYSCALL,PATH --raw -ts today >"$raw" 2>/dev/null || rc=$?
  fi
  awk '
    function field(rec, name,    re, v) {
      re = " " name "="
      if (index(rec, re) == 0) return ""
      v = substr(rec, index(rec, re) + length(re))
      sub(/ .*/, "", v)
      gsub(/"/, "", v)
      return v
    }
    {
      serial = $0; sub(/^.*msg=audit\([0-9.]+:/, "", serial); sub(/\).*$/, "", serial)
      if ($0 ~ /^type=SYSCALL/) {
        k = field($0, "key")
        if (k ~ /^automasapi-/) {
          key[serial] = k; uid[serial] = field($0, "uid"); auid[serial] = field($0, "auid")
          ok[serial] = field($0, "success"); exe[serial] = field($0, "exe"); order[++n] = serial
        }
      } else if ($0 ~ /^type=PATH/ && (serial in key)) {
        nm = field($0, "name")
        if (nm != "" && nm != "(null)" && field($0, "nametype") != "PARENT") pathname[serial] = nm
      }
    }
    END {
      for (i = 1; i <= n; i++) {
        s = order[i]
        printf "%s\t%s\t%s\t%s\t%s\t%s\n", key[s], uid[s], auid[s], ok[s], exe[s], pathname[s]
      }
    }' "$raw" >"$events" 2>/dev/null || true
  rm -f -- "$raw"
  counts="$(awk -F'\t' '{c[$1]++} END {for (k in c) printf "%s=%d ", k, c[k]}' "$events")"
  while IFS=$'\t' read -r key uid _ ok exe name; do
    [[ "$key" == automasapi-webcode-webuser ]] || continue
    if [[ -n "$name" && "$name" == /* ]] && pbx_runtime_writable_path "$name"; then
      continue
    fi
    if [[ "$ok" == yes ]]; then
      alerts=$((alerts + 1))
      hardening_log_line "$AUDIT_SUMMARY_LOG" "$(date -Is) ALERT web-runtime-user code write uid=${uid} exe=${exe} path=${name:-unknown}"
    else
      warns=$((warns + 1))
    fi
  done <"$events"
  rm -f -- "$events"
  hardening_log_line "$AUDIT_SUMMARY_LOG" "$(date -Is) summary ${counts:-no-events} unauthorized_web_writes=${alerts} blocked_web_writes=${warns}"
  printf 'last=%s %s unauthorized_web_writes=%s blocked_web_writes=%s\n' "$(date -Is)" "${counts:-no-events}" "$alerts" "$warns" \
    >"${HARDENING_DIR}/audit-summary.latest"
  if [[ "$alerts" -gt 0 ]]; then
    log "WARNING: ${alerts} successful web-code write(s) by the web runtime user; see ${AUDIT_SUMMARY_LOG}"
    send_security_alert "Automas monitor: ${alerts} unauthorized web-code write(s) by the web runtime user on $(hostname 2>/dev/null || echo host)" || true
  fi
  cap_log_file "$AUDIT_SUMMARY_LOG" 5242880
  return 0
}

# ---------------------------------------------------------------------------
# Security advisories and controlled package patching
# ---------------------------------------------------------------------------

advisory_pkg_mgr() {
  if command -v dnf >/dev/null 2>&1; then
    echo dnf
  elif command -v yum >/dev/null 2>&1; then
    echo yum
  else
    return 1
  fi
}

advisory_id_valid() {
  [[ "$1" =~ ^[A-Za-z]+-[0-9]{4}[:-][0-9A-Za-z._-]+$ ]]
}

advisory_state_name() {
  printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_'
}

package_is_protected() {
  local name="$1" pattern extra
  for pattern in "${PROTECTED_PACKAGE_PATTERNS[@]}"; do
    # shellcheck disable=SC2053
    [[ "$name" == $pattern ]] && return 0
  done
  extra="$(hardening_setting automasapi_advisory_protected_packages "")"
  for pattern in ${extra//,/ }; do
    # shellcheck disable=SC2053
    [[ "$name" == $pattern ]] && return 0
  done
  return 1
}

advisory_exclude_args() {
  local pattern extra
  for pattern in "${PROTECTED_PACKAGE_PATTERNS[@]}"; do
    printf -- '-x\n%s\n' "$pattern"
  done
  extra="$(hardening_setting automasapi_advisory_protected_packages "")"
  for pattern in ${extra//,/ }; do
    printf -- '-x\n%s\n' "$pattern"
  done
}

nevra_name() {
  local n="${1%.*}"
  n="${n%-*}"
  n="${n%-*}"
  printf '%s\n' "$n"
}

advisory_refresh_metadata() {
  local force="${1:-0}" mgr stamp="${HARDENING_DIR}/advisory-metadata.stamp" age
  mgr="$(advisory_pkg_mgr)" || return 1
  hardening_prepare_state
  if [[ "$force" != 1 && -f "$stamp" ]]; then
    age=$(( $(date +%s) - $(stat -c %Y "$stamp" 2>/dev/null || echo 0) ))
    if (( age < 43200 )); then
      return 0
    fi
  fi
  if run_bounded 300 "$mgr" -q makecache >/dev/null 2>&1; then
    touch "$stamp"
    return 0
  fi
  log "WARNING: repository metadata refresh failed; advisory status uses cached metadata"
  return 1
}

advisory_scan() {
  local mgr tmp out="${HARDENING_DIR}/advisories.available" rc=0
  mgr="$(advisory_pkg_mgr)" || return 1
  hardening_prepare_state
  tmp="$(mktemp "${HARDENING_DIR}/advisories.XXXXXX")"
  run_bounded 300 "$mgr" -q -C updateinfo list --security --available >"$tmp" 2>/dev/null || rc=$?
  if [[ "$rc" != 0 ]]; then
    rc=0
    run_bounded 300 "$mgr" -q updateinfo list --security --available >"$tmp" 2>/dev/null || rc=$?
  fi
  if [[ "$rc" != 0 ]]; then
    rm -f -- "$tmp"
    return 1
  fi
  awk 'NF >= 3 && $1 ~ /^[A-Za-z]+-[0-9][0-9][0-9][0-9][:-][0-9A-Za-z._-]+$/ {print $1 "|" $2 "|" $3}' "$tmp" | sort -u >"$out"
  rm -f -- "$tmp"
  chmod 0600 "$out"
  date -Is >"${HARDENING_DIR}/advisories.scanned"
  return 0
}

advisory_available_packages() {
  local id="$1"
  [[ -f "${HARDENING_DIR}/advisories.available" ]] || return 0
  awk -F'|' -v id="$id" '$1==id {print $3}' "${HARDENING_DIR}/advisories.available"
}

advisory_installed_packages() {
  local id="$1" mgr out
  mgr="$(advisory_pkg_mgr)" || return 0
  out="$(run_bounded 120 "$mgr" -q -C updateinfo list --installed --advisory="$id" 2>/dev/null || true)"
  awk -v id="$id" '$1==id && NF >= 3 {print $3}' <<<"$out"
}

advisory_cves() {
  local id="$1" mgr out
  mgr="$(advisory_pkg_mgr)" || return 0
  out="$(run_bounded 120 "$mgr" -q -C updateinfo info "$id" 2>/dev/null || true)"
  grep -Eo 'CVE-[0-9]{4}-[0-9]{4,}' <<<"$out" | sort -u || true
}

advisory_known() {
  local id="$1" mgr out
  mgr="$(advisory_pkg_mgr)" || return 1
  out="$(run_bounded 120 "$mgr" -q -C updateinfo info "$id" 2>/dev/null || true)"
  grep -Fq "$id" <<<"$out"
}

# Status from the vendor's own advisory metadata. Upstream version strings are never compared:
# Rocky backports fixes into the same upstream version with a new release number.
advisory_status() {
  local id="$1"
  if [[ -n "$(advisory_available_packages "$id")" ]]; then
    echo pending
  elif [[ -n "$(advisory_installed_packages "$id")" ]]; then
    echo applied
  elif advisory_known "$id"; then
    echo not-applicable
  else
    echo unknown
  fi
}

package_changelog_has_cve() {
  local name="$1" cve="$2" changelog
  changelog="$(rpm -q --changelog "$name" 2>/dev/null || true)"
  grep -Fq "$cve" <<<"$changelog"
}

advisory_policy_for() {
  local id="$1" nevra name auto list protected="" outside=""
  auto="$(hardening_setting automasapi_advisory_auto_packages "$DEFAULT_AUTO_PATCH_PACKAGES")"
  list=" ${auto//,/ } "
  while IFS= read -r nevra; do
    [[ -n "$nevra" ]] || continue
    name="$(nevra_name "$nevra")"
    if package_is_protected "$name"; then
      protected="${protected}${protected:+,}${name}"
    elif [[ "$list" != *" ${name} "* ]]; then
      outside="${outside}${outside:+,}${name}"
    fi
  done < <(advisory_available_packages "$id" | sort -u)
  if [[ -n "$protected" ]]; then
    printf 'protected:%s\n' "$protected"
  elif [[ -n "$outside" ]]; then
    printf 'approval:%s\n' "$outside"
  else
    echo auto
  fi
}

dnf_last_transaction_id() {
  local out
  out="$(run_bounded 60 dnf -q history list 2>/dev/null || true)"
  awk -F'|' '{gsub(/ /, "", $1)} $1 ~ /^[0-9]+$/ {print $1; exit}' <<<"$out"
}

advisory_smoke_check() {
  local names="$1"
  getent passwd root >/dev/null 2>&1 || return 1
  id root >/dev/null 2>&1 || return 1
  if [[ " ${names} " == *" shadow-utils "* ]]; then
    /usr/sbin/useradd -D >/dev/null 2>&1 || return 1
    getent shadow root >/dev/null 2>&1 || return 1
  fi
  return 0
}

pbx_services_snapshot() {
  local svc
  command -v systemctl >/dev/null 2>&1 || return 0
  for svc in asterisk httpd mariadb mysqld php-fpm; do
    if systemctl is-active "$svc" >/dev/null 2>&1; then
      printf '%s\n' "$svc"
    fi
  done
}

advisory_apply() {
  local id="$1" mode="${2:-approved}" mgr policy dir names="" nevra txn_before txn_after rc=0 services_before services_after restart_hint=""
  local -a excludes=()
  advisory_id_valid "$id" || { hardening_report FAILED "advisory ${id}" "invalid advisory identifier"; return 1; }
  mgr="$(advisory_pkg_mgr)" || { hardening_report SKIPPED "advisory ${id}" "dnf/yum unavailable"; return 0; }
  if [[ "$mgr" != dnf ]]; then
    hardening_report PENDING "advisory ${id}" "controlled patching requires dnf; apply manually"
    return 0
  fi
  if [[ -z "$(advisory_available_packages "$id")" ]]; then
    hardening_report APPLIED "advisory ${id}" "status=$(advisory_status "$id"); nothing to install"
    return 0
  fi
  policy="$(advisory_policy_for "$id")"
  case "$policy" in
    protected:*)
      hardening_report PENDING "advisory ${id}" "touches protected PBX/runtime packages (${policy#protected:}); patch manually in a maintenance window"
      return 0
      ;;
    approval:*)
      if [[ "$mode" == auto ]]; then
        hardening_report PENDING "advisory ${id}" "packages outside the auto-patch list (${policy#approval:}); approve with: automasapi-ctl security patch --advisory ${id} --confirm"
        return 0
      fi
      ;;
  esac
  while IFS= read -r nevra; do
    [[ -n "$nevra" ]] || continue
    names="${names}${names:+ }$(nevra_name "$nevra")"
  done < <(advisory_available_packages "$id" | sort -u)
  names="$(tr ' ' '\n' <<<"$names" | sort -u | paste -sd' ' -)"
  dir="${HARDENING_DIR}/patches/$(advisory_state_name "$id")"
  mkdir -p "${dir}/rpms"
  chmod 0700 "${HARDENING_DIR}/patches" "$dir" 2>/dev/null || true
  printf '%s\n' "$id" >"${dir}/id"
  # shellcheck disable=SC2086
  rpm -q $names >"${dir}/before" 2>/dev/null || true
  # Keep the installed builds locally so rollback works even after repositories move on.
  # shellcheck disable=SC2046
  run_bounded 300 dnf -q download --destdir "${dir}/rpms" $(cat "${dir}/before") >/dev/null 2>&1 || true
  mapfile -t excludes < <(advisory_exclude_args)
  services_before="$(pbx_services_snapshot)"
  txn_before="$(dnf_last_transaction_id)"
  log "Applying advisory ${id} (${names}) with protected PBX packages excluded"
  run_bounded 900 dnf -y -q upgrade-minimal --advisory="$id" --setopt=install_weak_deps=False "${excludes[@]}" \
    >>"${dir}/dnf.log" 2>&1 || rc=$?
  txn_after="$(dnf_last_transaction_id)"
  if [[ -n "$txn_after" && "$txn_after" != "$txn_before" ]]; then
    printf '%s\n' "$txn_after" >"${dir}/transaction"
  fi
  if [[ "$rc" != 0 ]]; then
    hardening_report FAILED "advisory ${id}" "dnf exit ${rc}; the transaction is atomic and installed packages were not changed. Log: ${dir}/dnf.log"
    return 1
  fi
  # shellcheck disable=SC2086
  rpm -q $names >"${dir}/after" 2>/dev/null || true
  if ! advisory_smoke_check "$names"; then
    log "WARNING: post-patch checks failed for ${id}; rolling back"
    advisory_rollback "$id" || true
    hardening_report FAILED "advisory ${id}" "post-patch account checks failed; previous packages restored"
    return 1
  fi
  services_after="$(pbx_services_snapshot)"
  if [[ "$services_before" != "$services_after" ]]; then
    log "WARNING: active service set changed during ${id}: before=[${services_before//$'\n'/ }] after=[${services_after//$'\n'/ }]"
  fi
  advisory_scan || true
  if command -v needs-restarting >/dev/null 2>&1; then
    restart_hint="$(run_bounded 60 needs-restarting -s 2>/dev/null | paste -sd, - || true)"
  fi
  date -Is >"${dir}/applied"
  hardening_report APPLIED "advisory ${id}" "updated ${names} to the vendor backport build ($(paste -sd' ' "${dir}/after")); no services restarted${restart_hint:+; services using old libraries until their next planned restart: ${restart_hint}}"
  return 0
}

advisory_rollback() {
  local id="$1" dir txn rc=0
  local -a excludes=()
  dir="${HARDENING_DIR}/patches/$(advisory_state_name "$id")"
  [[ -d "$dir" ]] || { hardening_report FAILED "advisory ${id} rollback" "no patch record"; return 1; }
  mapfile -t excludes < <(advisory_exclude_args)
  txn="$(tr -d '[:space:]' <"${dir}/transaction" 2>/dev/null || true)"
  if [[ "$txn" =~ ^[0-9]+$ ]]; then
    run_bounded 900 dnf -y -q history undo "$txn" "${excludes[@]}" >>"${dir}/dnf.log" 2>&1 || rc=$?
    if [[ "$rc" == 0 ]]; then
      hardening_report APPLIED "advisory ${id} rollback" "dnf transaction ${txn} undone"
      rm -f -- "${dir}/applied"
      return 0
    fi
  fi
  if compgen -G "${dir}/rpms/*.rpm" >/dev/null; then
    rc=0
    run_bounded 900 dnf -y -q downgrade "${dir}"/rpms/*.rpm >>"${dir}/dnf.log" 2>&1 || rc=$?
    if [[ "$rc" == 0 ]]; then
      hardening_report APPLIED "advisory ${id} rollback" "previous packages reinstalled from ${dir}/rpms"
      rm -f -- "${dir}/applied"
      return 0
    fi
  fi
  hardening_report FAILED "advisory ${id} rollback" "no reversible transaction or cached packages; see ${dir}/dnf.log"
  return 1
}

evaluate_scanner_findings() {
  local findings entry name cve
  findings="$(hardening_setting automasapi_scanner_findings "")"
  [[ -n "$findings" ]] || return 0
  : >"${HARDENING_DIR}/scanner-findings.latest"
  for entry in ${findings//,/ }; do
    name="${entry%%:*}"
    cve="${entry#*:}"
    [[ -n "$name" && "$cve" =~ ^CVE-[0-9]{4}-[0-9]+$ ]] || continue
    if ! rpm -q "$name" >/dev/null 2>&1; then
      printf '%s %s not-installed\n' "$name" "$cve" >>"${HARDENING_DIR}/scanner-findings.latest"
    elif package_changelog_has_cve "$name" "$cve"; then
      printf '%s %s fixed-by-vendor-backport %s\n' "$name" "$cve" "$(rpm -q "$name" | paste -sd' ' -)" >>"${HARDENING_DIR}/scanner-findings.latest"
    else
      printf '%s %s no-vendor-fix-installed %s\n' "$name" "$cve" "$(rpm -q "$name" | paste -sd' ' -)" >>"${HARDENING_DIR}/scanner-findings.latest"
    fi
  done
  chmod 0600 "${HARDENING_DIR}/scanner-findings.latest"
  return 0
}

tracked_advisories() {
  hardening_setting automasapi_tracked_advisories "$DEFAULT_TRACKED_ADVISORIES" | tr ',' '\n' | awk 'NF {print $1}'
}

record_tracked_advisories() {
  local id status cves name evidence line
  : >"${HARDENING_DIR}/tracked-advisories.latest"
  while IFS= read -r id; do
    advisory_id_valid "$id" || continue
    status="$(advisory_status "$id")"
    evidence=""
    if [[ "$status" == applied ]]; then
      cves="$(advisory_cves "$id" | paste -sd' ' -)"
      while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        name="$(nevra_name "$name")"
        for line in $cves; do
          if package_changelog_has_cve "$name" "$line"; then
            evidence="${evidence}${evidence:+ }${line}:${name}"
          fi
        done
      done < <(advisory_installed_packages "$id" | sort -u)
    fi
    printf '%s %s%s\n' "$id" "$status" "${evidence:+ backport=${evidence}}" >>"${HARDENING_DIR}/tracked-advisories.latest"
  done < <(tracked_advisories)
  chmod 0600 "${HARDENING_DIR}/tracked-advisories.latest"
  return 0
}

advisory_install_phase() {
  local id total important approved_dir="${HARDENING_DIR}/advisory-approved" approved state_name
  if ! advisory_pkg_mgr >/dev/null 2>&1; then
    hardening_report SKIPPED "security-advisories" "dnf/yum updateinfo unavailable on this host"
    return 0
  fi
  advisory_refresh_metadata 1 || true
  if ! advisory_scan; then
    hardening_report FAILED "security-advisories" "updateinfo query failed; check repository access"
    return 1
  fi
  if [[ "${HARDENING_SKIP_PATCHING:-0}" != 1 ]]; then
    if [[ -d "$approved_dir" ]]; then
      for approved in "$approved_dir"/*; do
        [[ -f "$approved" ]] || continue
        id="$(tr -d '[:space:]' <"$approved")"
        if advisory_id_valid "$id"; then
          if advisory_apply "$id" approved; then
            rm -f -- "$approved"
          fi
        fi
      done
    fi
    if hardening_enabled automasapi_advisory_autopatch 1; then
      while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        if [[ "$(advisory_policy_for "$id")" == auto ]]; then
          advisory_apply "$id" auto || true
        fi
      done < <(awk -F'|' '{print $1}' "${HARDENING_DIR}/advisories.available" | sort -u)
    fi
  else
    hardening_report SKIPPED "advisory-patching" "--skip-package-patching requested"
  fi
  record_tracked_advisories
  evaluate_scanner_findings
  total="$(awk -F'|' '{print $1}' "${HARDENING_DIR}/advisories.available" | sort -u | wc -l | tr -d ' ')"
  important="$(awk -F'|' '$2 ~ /^(Critical|Important)/ {print $1}' "${HARDENING_DIR}/advisories.available" | sort -u | wc -l | tr -d ' ')"
  while read -r id state_name _; do
    case "$state_name" in
      applied) hardening_report APPLIED "advisory ${id}" "installed (vendor backport confirmed by advisory metadata)" ;;
      pending) hardening_report PENDING "advisory ${id}" "fix available; automasapi-ctl security advisories shows policy" ;;
      not-applicable) hardening_report SKIPPED "advisory ${id}" "affected packages are not installed" ;;
      *) hardening_report PENDING "advisory ${id}" "not yet published in repository metadata; checked hourly" ;;
    esac
  done <"${HARDENING_DIR}/tracked-advisories.latest"
  if [[ "${total:-0}" -gt 0 ]]; then
    hardening_report PENDING "security-advisories" "${total} security advisories still available (${important} critical/important); review with automasapi-ctl security advisories"
  else
    hardening_report APPLIED "security-advisories" "no outstanding security advisories in repository metadata"
  fi
  return 0
}

advisory_monitor() {
  local previous current new
  advisory_pkg_mgr >/dev/null 2>&1 || return 0
  previous="$(awk -F'|' '{print $1}' "${HARDENING_DIR}/advisories.available" 2>/dev/null | sort -u || true)"
  advisory_refresh_metadata 0 || true
  advisory_scan || return 0
  record_tracked_advisories
  evaluate_scanner_findings
  current="$(awk -F'|' '$2 ~ /^(Critical|Important)/ {print $1}' "${HARDENING_DIR}/advisories.available" | sort -u || true)"
  new="$(comm -13 <(printf '%s\n' "$previous") <(printf '%s\n' "$current") | awk 'NF' | paste -sd' ' - || true)"
  if [[ -n "$new" ]]; then
    log "WARNING: new critical/important security advisories available: ${new}"
    send_security_alert "Automas monitor: new security advisories on $(hostname 2>/dev/null || echo host): ${new}" || true
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Web headers, session cookies, CSP report-only, version disclosure, CSRF review
# ---------------------------------------------------------------------------

web_session_samesite() {
  local v
  v="$(hardening_setting automasapi_session_samesite Lax)"
  case "${v,,}" in
    strict) echo Strict ;;
    *) echo Lax ;;
  esac
}

web_frame_options() {
  local v
  v="$(hardening_setting automasapi_frame_options SAMEORIGIN)"
  case "${v^^}" in
    DENY) echo DENY ;;
    OFF|NONE|DISABLED) echo off ;;
    *) echo SAMEORIGIN ;;
  esac
}

csrf_origin_mode() {
  local v
  v="$(hardening_setting automasapi_csrf_origin_check report)"
  case "${v,,}" in
    off|0|disabled) echo off ;;
    enforce|block)
      if hardening_approved csrf.enforce; then echo enforce; else echo report; fi
      ;;
    *) echo report ;;
  esac
}

web_csp_policy() {
  printf "default-src 'self'; script-src 'self' 'unsafe-inline' 'unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; connect-src 'self' ws: wss:; media-src 'self' data: blob: mediastream:; frame-src 'self'; worker-src 'self' blob:; frame-ancestors 'self'; object-src 'none'; base-uri 'self'; form-action 'self'; report-uri %s/cspreport" \
    "${PUBLIC_URL_PATH:-/pbxapi}"
}

render_web_security_conf() {
  local samesite frame csrf api_re cookie_re origin_expr log_directive=CustomLog av
  samesite="$(web_session_samesite)"
  frame="$(web_frame_options)"
  csrf="$(csrf_origin_mode)"
  api_re="$(printf '%s' "${PUBLIC_URL_PATH:-/pbxapi}" | sed 's/[.[\*^$()+?{|]/\\&/g')"
  cookie_re='(?i)^((?:PHPSESSID|issabelSession|[a-z0-9_]*sess[a-z0-9_]*)='
  origin_expr="%{REQUEST_METHOD} == 'POST' && -n req('Origin') && req('Origin') != 'https://%{HTTP_HOST}' && req('Origin') != 'http://%{HTTP_HOST}' && %{REQUEST_URI} !~ m#^${api_re}(/|\$)#"
  av="$(apache_version)"
  if [[ -n "$av" ]] && version_ge "$av" 2.4.19; then
    log_directive=GlobalLog
  fi
  echo "$HEADERS_MARKER"
  echo "# Generated by install/update. Rollback: automasapi-ctl security hardening rollback --confirm"
  echo "ServerTokens Prod"
  echo "ServerSignature Off"
  echo "TraceEnable Off"
  echo "<IfModule mod_headers.c>"
  echo "    Header unset X-Powered-By"
  echo "    Header always unset X-Powered-By"
  echo "</IfModule>"
  echo
  echo "# setifempty keeps stricter values already sent by Issabel, modules or the API directory."
  echo "<Directory \"/var/www/html\">"
  echo "    <IfModule mod_headers.c>"
  echo "        Header always setifempty X-Content-Type-Options \"nosniff\""
  if [[ "$frame" != off ]]; then
    echo "        Header always setifempty X-Frame-Options \"${frame}\""
  fi
  echo "        Header always setifempty Referrer-Policy \"strict-origin-when-cross-origin\""
  echo "        Header always setifempty Permissions-Policy \"camera=(self), microphone=(self), geolocation=(), payment=(), usb=()\""
  if hardening_enabled automasapi_csp_report_only 1; then
    echo "        Header always setifempty Content-Security-Policy-Report-Only \"$(web_csp_policy)\""
  fi
  if hardening_enabled automasapi_hsts 0; then
    echo "        Header always setifempty Strict-Transport-Security \"max-age=15552000\" \"expr=%{HTTPS} == 'on'\""
  fi
  local table
  for table in "" "always "; do
    echo "        Header ${table}edit Set-Cookie \"${cookie_re}(?!.*;[ ]*httponly(?:;|\$)).*)\$\" \"\$1; HttpOnly\""
    echo "        Header ${table}edit Set-Cookie \"${cookie_re}(?!.*;[ ]*samesite=).*)\$\" \"\$1; SameSite=${samesite}\""
    echo "        Header ${table}edit Set-Cookie \"${cookie_re}(?!.*;[ ]*secure(?:;|\$)).*)\$\" \"\$1; Secure\" \"expr=%{HTTPS} == 'on'\""
  done
  echo "    </IfModule>"
  if [[ "$csrf" == enforce ]]; then
    echo "    <If \"${origin_expr}\">"
    echo "        Require all denied"
    echo "    </If>"
  fi
  echo "</Directory>"
  if [[ "$csrf" != off ]]; then
    echo
    echo "# Cross-origin POST review for the Issabel GUI (API excluded). Logs path only, never queries or bodies."
    echo "<IfModule mod_setenvif.c>"
    echo "    SetEnvIfExpr \"${origin_expr}\" AUTOMAS_CROSS_ORIGIN_POST=1"
    echo "</IfModule>"
    echo "<IfModule mod_log_config.c>"
    echo "    ${log_directive} logs/automas-csrf.log \"%{%Y-%m-%dT%H:%M:%S%z}t %a %m %U origin=\\\"%{Origin}i\\\" mode=${csrf}\" env=AUTOMAS_CROSS_ORIGIN_POST"
    echo "</IfModule>"
  fi
}

render_php_security_ini() {
  local samesite ver
  samesite="$(web_session_samesite)"
  ver="$(php_version)"
  echo "$PHP_INI_MARKER"
  echo "; Rollback: automasapi-ctl security hardening rollback --confirm"
  echo "expose_php = Off"
  echo "session.cookie_httponly = 1"
  echo "session.use_strict_mode = 1"
  echo "session.use_only_cookies = 1"
  if [[ -n "$ver" ]] && version_ge "$ver" 7.3.0; then
    echo "session.cookie_samesite = \"${samesite}\""
  fi
}

php_runtime_reload() {
  command -v systemctl >/dev/null 2>&1 || return 0
  if systemctl is-active php-fpm >/dev/null 2>&1; then
    if command -v php-fpm >/dev/null 2>&1 && ! php-fpm -t >/dev/null 2>&1; then
      return 1
    fi
    systemctl reload php-fpm >/dev/null 2>&1 || return 1
  fi
  return 0
}

web_probe_paths() {
  printf '%s\n' /index.php /admin/config.php "${PUBLIC_URL_PATH:-/pbxapi}/authenticate"
}

web_probe_snapshot() {
  local origin path
  for origin in http://127.0.0.1 https://127.0.0.1; do
    while IFS= read -r path; do
      printf '%s%s %s\n' "$origin" "$path" "$(http_status "${origin}${path}")"
    done < <(web_probe_paths)
  done
}

web_probe_equivalent() {
  local before="$1" after="$2" url code_before code_after
  while read -r url code_before; do
    [[ -n "$url" ]] || continue
    code_after="$(awk -v u="$url" '$1==u {print $2; exit}' <<<"$after")"
    if [[ "$code_before" == "$code_after" ]]; then
      continue
    fi
    if [[ "${code_before:0:1}" =~ ^[23]$ && "${code_after:0:1}" =~ ^[23]$ ]]; then
      continue
    fi
    log "WARNING: ${url} changed from HTTP ${code_before} to ${code_after}"
    return 1
  done <<<"$before"
  return 0
}

web_response_headers() {
  command -v curl >/dev/null 2>&1 || return 0
  curl -k -sS -D - -o /dev/null --max-time 10 "$1" 2>/dev/null || true
}

web_security_verify_headers() {
  local headers url
  for url in http://127.0.0.1/index.php https://127.0.0.1/index.php; do
    headers="$(web_response_headers "$url")"
    [[ -n "$headers" ]] || continue
    if ! grep -qi '^x-content-type-options:' <<<"$headers"; then
      return 1
    fi
    if grep -Eqi '^server:.*[0-9]' <<<"$headers" || grep -qi '^x-powered-by:' <<<"$headers"; then
      return 1
    fi
    return 0
  done
  return 0
}

csrf_review() {
  local out="${HARDENING_DIR}/csrf-review" referer="unknown" f
  for f in /var/www/html/configs/default.conf.php /var/www/html/libs/paloSantoConfig.class.php; do
    if [[ -f "$f" ]] && grep -qi 'CHECKREFERER' "$f"; then
      referer="$(grep -i 'CHECKREFERER' "$f" | awk 'NR==1' | tr -d '\r' | sed 's/^[[:space:]]*//' || true)"
      break
    fi
  done
  {
    echo "reviewed=$(date -Is)"
    echo "origin_check=$(csrf_origin_mode)"
    echo "issabel_checkreferer=${referer}"
    echo "session_cookie_samesite=$(web_session_samesite)"
    echo "api_auth=JWT bearer tokens (cookie-free; not CSRF-exposed)"
  } >"$out"
  chmod 0600 "$out"
  return 0
}

apply_web_security_controls() {
  local conf tmp_conf tmp_ini snap before after ok=1 changed=0
  [[ -n "${APACHE_CONF_DIR:-}" ]] || detect_runtime
  if [[ -z "${APACHE_CONF_DIR:-}" || ! -d /var/www/html ]]; then
    hardening_report SKIPPED "web-security-headers" "Apache web root not detected"
    return 0
  fi
  if ! apache_module_loaded headers_module; then
    hardening_report PENDING "web-security-headers" "mod_headers is not loaded; headers and cookie flags not applied"
    return 0
  fi
  conf="${APACHE_CONF_DIR}/${HEADERS_CONF_NAME}"
  if [[ -f "$conf" ]] && ! grep -Fxq "$HEADERS_MARKER" "$conf"; then
    hardening_report FAILED "web-security-headers" "${conf} exists without the Automas marker; left unchanged"
    return 1
  fi
  hardening_prepare_state
  tmp_conf="$(mktemp "${HARDENING_DIR}/headers.XXXXXX")"
  tmp_ini="$(mktemp "${HARDENING_DIR}/phpini.XXXXXX")"
  render_web_security_conf >"$tmp_conf"
  render_php_security_ini >"$tmp_ini"
  if ! cmp -s "$tmp_conf" "$conf" 2>/dev/null; then changed=1; fi
  if [[ -d /etc/php.d ]] && ! cmp -s "$tmp_ini" "$PHP_SECURITY_INI" 2>/dev/null; then changed=1; fi
  csrf_review
  if [[ "$changed" == 0 ]]; then
    rm -f -- "$tmp_conf" "$tmp_ini"
    if ! web_security_verify_headers; then
      hardening_report PENDING "web-security-headers" "configuration present but headers not observed on localhost; check for proxies or overrides"
    fi
    return 0
  fi
  snap="$(hardening_new_snapshot)"
  hardening_snapshot_file "$snap" "$conf"
  hardening_snapshot_file "$snap" "$PHP_SECURITY_INI"
  hardening_preserve_original "$conf"
  hardening_preserve_original "$PHP_SECURITY_INI"
  before="$(web_probe_snapshot)"
  install -o root -g root -m 0644 "$tmp_conf" "$conf"
  if [[ -d /etc/php.d ]]; then
    install -o root -g root -m 0644 "$tmp_ini" "$PHP_SECURITY_INI"
  fi
  rm -f -- "$tmp_conf" "$tmp_ini"
  if command -v restorecon >/dev/null 2>&1; then
    restorecon "$conf" "$PHP_SECURITY_INI" >/dev/null 2>&1 || true
  fi
  if webroot_reload && php_runtime_reload; then
    after="$(web_probe_snapshot)"
    web_probe_equivalent "$before" "$after" || ok=0
  else
    ok=0
  fi
  if [[ "$ok" != 1 ]]; then
    hardening_restore_snapshot "$snap"
    webroot_reload || true
    php_runtime_reload || true
    rm -rf -- "$snap"
    hardening_report FAILED "web-security-headers" "configtest, reload or GUI/API probe failed; previous configuration restored"
    return 1
  fi
  rm -rf -- "$snap"
  hardening_report APPLIED "web-security-headers" "nosniff, frame=$(web_frame_options), referrer, permissions, CSP report-only, ServerTokens Prod, expose_php Off, session cookies HttpOnly/SameSite=$(web_session_samesite)/Secure on HTTPS, cross-origin POST $(csrf_origin_mode)"
  if ! web_security_verify_headers; then
    hardening_report PENDING "web-security-headers" "configuration loaded but headers not observed on localhost; check for proxies or overrides"
  fi
  return 0
}

# ---------------------------------------------------------------------------
# ModSecurity with OWASP CRS (DetectionOnly by default)
# ---------------------------------------------------------------------------

modsecurity_mode() {
  local m
  m="$(hardening_setting automasapi_modsecurity detect)"
  case "${m,,}" in
    off|0|disabled|no) echo off ;;
    on|block|blocking)
      if hardening_approved modsecurity.blocking; then echo on; else echo detect; fi
      ;;
    *) echo detect ;;
  esac
}

modsecurity_body_limit() {
  local upload
  upload="$(hardening_setting automasapi_max_upload_size 10485760)"
  [[ "$upload" =~ ^[0-9]+$ ]] || upload=10485760
  if (( upload < 13107200 )); then upload=13107200; else upload=$((upload + 1048576)); fi
  printf '%s\n' "$upload"
}

render_modsecurity_conf() {
  local mode="$1" full="${2:-1}" engine=DetectionOnly public="${PUBLIC_URL_PATH:-/pbxapi}"
  [[ "$mode" == on ]] && engine=On
  echo "$MODSEC_MARKER"
  echo "# Generated by install/update. Mode: ${mode}. Blocking requires approval (--enable-modsecurity-blocking)."
  echo "<IfModule security2_module>"
  echo "    SecRuleEngine ${engine}"
  echo "    SecRequestBodyAccess On"
  echo "    SecRequestBodyLimit $(modsecurity_body_limit)"
  echo "    SecRequestBodyNoFilesLimit 8388608"
  echo "    SecRequestBodyLimitAction ProcessPartial"
  echo "    SecResponseBodyAccess Off"
  echo "    SecPcreMatchLimit 100000"
  echo "    SecPcreMatchLimitRecursion 100000"
  echo "    SecAuditEngine RelevantOnly"
  echo "    SecAuditLogRelevantStatus \"^(?:5|4(?!04))\""
  echo "    SecAuditLogParts AHZ"
  echo "    SecAuditLogType Serial"
  echo "    SecAuditLog ${MODSEC_AUDIT_LOG}"
  echo "    SecDebugLogLevel 0"
  echo "    SecRule REQUEST_FILENAME \"@beginsWith ${public}/cspreport\" \"id:9400110,phase:1,pass,nolog,ctl:ruleEngine=Off\""
  if [[ "$full" == 1 ]]; then
    echo "    SecAction \"id:9400120,phase:5,pass,nolog,sanitiseArg:input_pass,sanitiseArg:password,sanitiseArg:passwd,sanitiseArg:secret,sanitiseArg:access_token,sanitiseArg:refresh_token,sanitiseRequestHeader:Authorization,sanitiseRequestHeader:Cookie,sanitiseResponseHeader:Set-Cookie\""
    echo "    SecRuleUpdateTargetByTag \"OWASP_CRS\" \"!ARGS:input_pass|!ARGS:password|!ARGS:passwd|!ARGS:secret|!ARGS:access_token|!ARGS:refresh_token|!ARGS:json.password|!ARGS:json.access_token|!ARGS:json.refresh_token|!REQUEST_HEADERS:Authorization|!REQUEST_COOKIES:PHPSESSID\""
  fi
  echo "</IfModule>"
}

modsecurity_write_off_conf() {
  {
    echo "$MODSEC_MARKER"
    echo "# Rule engine disabled by Automas (setting off or remediation rolled back)."
    echo "<IfModule security2_module>"
    echo "    SecRuleEngine Off"
    echo "</IfModule>"
  } >"$1"
  chmod 0644 "$1"
}

modsecurity_operator_managed() {
  [[ -f "${HARDENING_DIR}/modsecurity.installed" || -f "${APACHE_CONF_DIR}/${MODSEC_CONF_NAME}" ]] && return 1
  apache_module_loaded security2_module || return 1
  grep -RqsE '^[[:space:]]*SecRuleEngine[[:space:]]+On' /etc/httpd/conf.d /etc/httpd/modsecurity.d 2>/dev/null
}

modsecurity_compat_reason() {
  local ver free_mb avail_kb
  [[ "${APACHE_CONF_DIR:-}" == /etc/httpd/conf.d ]] || { echo "automatic install supports the Rocky/Issabel httpd layout only"; return 0; }
  advisory_pkg_mgr >/dev/null 2>&1 || { echo "dnf/yum unavailable"; return 0; }
  ver="$(apache_version)"
  if [[ -z "$ver" ]] || version_lt "$ver" 2.4.0; then
    echo "Apache 2.4 required (found ${ver:-unknown})"
    return 0
  fi
  free_mb="$(df -Pm /var/log 2>/dev/null | awk 'NR==2 {print $4}')"
  if [[ "$free_mb" =~ ^[0-9]+$ && "$free_mb" -lt 512 ]]; then
    echo "less than 512 MB free on /var/log"
    return 0
  fi
  avail_kb="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null)"
  if [[ "$avail_kb" =~ ^[0-9]+$ && "$avail_kb" -lt 262144 ]]; then
    echo "less than 256 MB memory available"
    return 0
  fi
  if command -v apachectl >/dev/null 2>&1 && ! apachectl configtest >/dev/null 2>&1; then
    echo "existing Apache configuration fails configtest"
    return 0
  fi
  return 0
}

modsecurity_probe_ok() {
  local base="$1" code
  code="$(http_status "http://127.0.0.1/index.php?automas_waf_probe=%3Cscript%3Ealert(1)%3C%2Fscript%3E")"
  if [[ "$(modsecurity_mode)" == detect && "$code" == 403 && "$base" != 403 ]]; then
    return 1
  fi
  if command -v curl >/dev/null 2>&1; then
    code="$(head -c 1048576 /dev/zero | tr '\0' 'a' | curl -k -sS -o /dev/null -w '%{http_code}' --max-time 15 \
      -H 'Content-Type: application/x-www-form-urlencoded' --data-binary @- 'http://127.0.0.1/index.php' 2>/dev/null || true)"
    if [[ "$code" == 413 && "$base" != 413 ]]; then
      return 1
    fi
  fi
  return 0
}

apply_modsecurity_detection() {
  local mode conf pkgconf=/etc/httpd/conf.d/mod_security.conf reason snap before after base ok=1 installed_now=0 full mgr
  local -a excludes=()
  [[ -n "${APACHE_CONF_DIR:-}" ]] || detect_runtime
  mode="$(modsecurity_mode)"
  conf="${APACHE_CONF_DIR}/${MODSEC_CONF_NAME}"
  if [[ "$mode" == off ]]; then
    if [[ -f "$conf" ]] && ! grep -Eq '^[[:space:]]*SecRuleEngine[[:space:]]+Off' "$conf"; then
      hardening_preserve_original "$conf"
      modsecurity_write_off_conf "$conf"
      webroot_reload || true
      hardening_report APPLIED "modsecurity" "rule engine Off (automasapi_modsecurity=off)"
    fi
    return 0
  fi
  if [[ -f "$conf" ]] && ! grep -Fxq "$MODSEC_MARKER" "$conf"; then
    hardening_report FAILED "modsecurity" "${conf} exists without the Automas marker; left unchanged"
    return 1
  fi
  if modsecurity_operator_managed; then
    hardening_report SKIPPED "modsecurity" "operator-managed ModSecurity already enforcing; left unchanged"
    return 0
  fi
  reason="$(modsecurity_compat_reason)"
  if [[ -n "$reason" ]]; then
    hardening_report PENDING "modsecurity" "compatibility check: ${reason}"
    return 0
  fi
  hardening_prepare_state
  if [[ -f "$conf" ]] && cmp -s <(render_modsecurity_conf "$mode" 1) "$conf" && apache_module_loaded security2_module; then
    return 0
  fi
  snap="$(hardening_new_snapshot)"
  hardening_snapshot_file "$snap" "$conf"
  hardening_snapshot_file "$snap" "$pkgconf"
  hardening_preserve_original "$conf"
  before="$(web_probe_snapshot)"
  base="$(http_status "http://127.0.0.1/index.php")"
  render_modsecurity_conf "$mode" 1 >"$conf"
  chmod 0644 "$conf"
  if ! rpm -q mod_security >/dev/null 2>&1 || ! rpm -q mod_security_crs >/dev/null 2>&1; then
    mgr="$(advisory_pkg_mgr)"
    mapfile -t excludes < <(printf -- '-x\n%s\n' 'httpd*' 'php*' 'asterisk*' 'mariadb*' 'MariaDB*' 'kernel*' 'issabel*' 'openssl*' 'glibc*' 'systemd*')
    if ! run_bounded 600 "$mgr" -y -q install mod_security mod_security_crs --setopt=install_weak_deps=False "${excludes[@]}" \
      >"${HARDENING_DIR}/modsecurity-install.log" 2>&1; then
      hardening_restore_snapshot "$snap"
      rm -rf -- "$snap"
      hardening_report FAILED "modsecurity" "package install failed or would change protected packages; nothing changed (${HARDENING_DIR}/modsecurity-install.log)"
      return 1
    fi
    touch "${HARDENING_DIR}/modsecurity.installed"
    installed_now=1
  fi
  if [[ -f "$pkgconf" ]] && grep -Eq '^[[:space:]]*SecRuleEngine[[:space:]]+On' "$pkgconf"; then
    sed -i -E 's/^([[:space:]]*)SecRuleEngine[[:space:]]+On/\1SecRuleEngine DetectionOnly/' "$pkgconf"
  fi
  full=1
  if ! { command -v apachectl >/dev/null 2>&1 && apachectl configtest >/dev/null 2>&1; }; then
    full=0
    render_modsecurity_conf "$mode" 0 >"$conf"
  fi
  if webroot_reload && apache_module_loaded security2_module; then
    after="$(web_probe_snapshot)"
    web_probe_equivalent "$before" "$after" || ok=0
    modsecurity_probe_ok "$base" || ok=0
  else
    ok=0
  fi
  if [[ "$ok" != 1 ]]; then
    hardening_restore_snapshot "$snap"
    if [[ "$installed_now" == 1 ]]; then
      run_bounded 300 "$(advisory_pkg_mgr)" -y -q remove mod_security_crs mod_security >/dev/null 2>&1 || true
      rm -f -- "${HARDENING_DIR}/modsecurity.installed"
    fi
    webroot_reload || true
    rm -rf -- "$snap"
    hardening_report FAILED "modsecurity" "configtest or GUI/API compatibility probe failed; ModSecurity removed and Apache restored"
    return 1
  fi
  rm -rf -- "$snap"
  hardening_report APPLIED "modsecurity" "OWASP CRS loaded with SecRuleEngine $( [[ "$mode" == on ]] && echo On || echo DetectionOnly ); audit log ${MODSEC_AUDIT_LOG} capped at $(hardening_setting automasapi_modsecurity_audit_log_max_mb 50) MB$( [[ "$full" == 1 ]] && echo '; credentials and tokens excluded from rules and logs' || echo '; credential exclusions unsupported by this CRS build' )"
  return 0
}

modsecurity_monitor() {
  local max_mb
  max_mb="$(hardening_setting automasapi_modsecurity_audit_log_max_mb 50)"
  [[ "$max_mb" =~ ^[0-9]+$ && "$max_mb" -gt 0 ]] || max_mb=50
  cap_log_file "$MODSEC_AUDIT_LOG" $((max_mb * 1048576))
  return 0
}

# ---------------------------------------------------------------------------
# JavaScript dependencies
# ---------------------------------------------------------------------------

js_library_version() {
  local head
  head="$(head -c 2048 "$1" 2>/dev/null | tr -d '\0' || true)"
  if [[ "$head" =~ jQuery[[:space:]]UI[[:space:]]-[[:space:]]v([0-9]+\.[0-9]+\.[0-9]+) ]] \
    || [[ "$head" =~ jQuery[[:space:]]UI[[:space:]]([0-9]+\.[0-9]+(\.[0-9]+)?) ]]; then
    echo "jquery-ui ${BASH_REMATCH[1]}"
  elif [[ "$head" =~ jQuery[[:space:]](JavaScript[[:space:]]Library[[:space:]])?v([0-9]+\.[0-9]+(\.[0-9]+)?) ]]; then
    echo "jquery ${BASH_REMATCH[2]}"
  elif [[ "$head" =~ Bootstrap[[:space:]]v([0-9]+\.[0-9]+\.[0-9]+) ]]; then
    echo "bootstrap ${BASH_REMATCH[1]}"
  elif [[ "$head" =~ [Mm]oment(\.js)?[[:space:]:]+v?([0-9]+\.[0-9]+\.[0-9]+) ]]; then
    echo "moment ${BASH_REMATCH[2]}"
  fi
}

js_vulnerability() {
  local lib="$1" ver="$2"
  case "$lib" in
    jquery)
      if version_lt "$ver" 1.9.0; then echo "CVE-2012-6708 CVE-2015-9251 CVE-2019-11358 CVE-2020-11022 CVE-2020-11023"
      elif version_lt "$ver" 3.0.0; then echo "CVE-2015-9251 CVE-2019-11358 CVE-2020-11022 CVE-2020-11023"
      elif version_lt "$ver" 3.4.0; then echo "CVE-2019-11358 CVE-2020-11022 CVE-2020-11023"
      elif version_lt "$ver" 3.5.0; then echo "CVE-2020-11022 CVE-2020-11023"
      fi
      ;;
    jquery-ui)
      if version_lt "$ver" 1.13.2; then echo "CVE-2016-7103 CVE-2021-41182 CVE-2021-41183 CVE-2021-41184 CVE-2022-31160"; fi
      ;;
    bootstrap)
      if [[ "$ver" == 3.* ]] && version_lt "$ver" 3.4.1; then echo "CVE-2018-14040 CVE-2018-14041 CVE-2018-14042 CVE-2019-8331"
      elif [[ "$ver" == 4.* ]] && version_lt "$ver" 4.3.1; then echo "CVE-2018-14040 CVE-2018-14041 CVE-2018-14042 CVE-2019-8331"
      elif [[ "$ver" == 2.* ]]; then echo "CVE-2018-14040 CVE-2018-14041 CVE-2018-14042 CVE-2019-8331"
      fi
      ;;
    moment)
      if version_lt "$ver" 2.29.4; then echo "CVE-2022-24785 CVE-2022-31129"; fi
      ;;
  esac
}

js_candidate_files() {
  run_bounded 90 find /var/www/html -xdev -type f -size -4M \
    \( -iname '*jquery*.js' -o -iname '*bootstrap*.js' -o -iname '*moment*.js' \) \
    ! -path "${PUBLIC_ROOT:-/var/www/html/pbxapi}/*" ! -path '*/node_modules/*' -print 2>/dev/null | awk 'NR<=2000' || true
}

js_has_backport() {
  grep -Fq "$JS_BACKPORT_BEGIN" "$1" 2>/dev/null
}

js_apply_backport() {
  local file="$1" backport="$2" url code_before content
  [[ -f "$file" && ! -L "$file" ]] || return 1
  js_has_backport "$file" && return 0
  url="http://127.0.0.1${file#/var/www/html}"
  code_before="$(http_status "$url")"
  hardening_preserve_original "$file" || return 1
  { printf '\n'; cat "$backport"; } >>"$file" || return 1
  if [[ "$code_before" == 200 ]] && command -v curl >/dev/null 2>&1; then
    content="$(curl -k -sS --max-time 10 "$url" 2>/dev/null | tail -c 8192 || true)"
    if ! grep -Fq "$JS_BACKPORT_END" <<<"$content"; then
      js_strip_backport "$file"
      return 1
    fi
  fi
  return 0
}

js_strip_backport() {
  local file="$1" tmp original
  js_has_backport "$file" || return 0
  tmp="$(mktemp "${file}.automas.XXXXXX")"
  awk -v b="$JS_BACKPORT_BEGIN" -v e="$JS_BACKPORT_END" '
    index($0, b) == 1 {skip = 1}
    !skip {print}
    skip && index($0, e) == 1 {skip = 0}' "$file" >"$tmp"
  original="${HARDENING_ORIGINALS}/files/$(hardening_key_for_path "$file")"
  if [[ -f "$original" && "$(cat "$tmp")" == "$(cat "$original")" ]]; then
    cat "$original" >"$file"
  else
    cat "$tmp" >"$file"
  fi
  rm -f -- "$tmp"
  return 0
}

apply_js_dependency_controls() {
  local backport file info lib ver cves inventory="${HARDENING_DIR}/js-inventory.latest" patched=0 failed=0 vulnerable=0 reported=0 apply=1
  hardening_prepare_state
  backport="$(hardening_template config/js/automas-jquery-backport.js || true)"
  hardening_enabled automasapi_js_backports 1 || apply=0
  [[ -n "$backport" ]] || apply=0
  : >"$inventory"
  while IFS= read -r file; do
    [[ -n "$file" ]] || continue
    info="$(js_library_version "$file")"
    [[ -n "$info" ]] || continue
    lib="${info%% *}"
    ver="${info#* }"
    cves="$(js_vulnerability "$lib" "$ver")"
    if [[ -z "$cves" ]]; then
      printf 'ok|%s|%s|%s|\n' "$lib" "$ver" "$file" >>"$inventory"
      continue
    fi
    vulnerable=$((vulnerable + 1))
    if [[ "$lib" == jquery ]]; then
      if js_has_backport "$file"; then
        printf 'backported|%s|%s|%s|%s\n' "$lib" "$ver" "$file" "$cves" >>"$inventory"
      elif [[ "$apply" == 1 ]] && js_apply_backport "$file" "$backport"; then
        patched=$((patched + 1))
        printf 'backported|%s|%s|%s|%s\n' "$lib" "$ver" "$file" "$cves" >>"$inventory"
      else
        if [[ "$apply" == 1 ]]; then failed=$((failed + 1)); fi
        printf 'vulnerable|%s|%s|%s|%s\n' "$lib" "$ver" "$file" "$cves" >>"$inventory"
      fi
    else
      reported=$((reported + 1))
      printf 'report-only|%s|%s|%s|%s\n' "$lib" "$ver" "$file" "$cves" >>"$inventory"
    fi
  done < <(js_candidate_files)
  chmod 0600 "$inventory"
  if [[ "$vulnerable" == 0 ]]; then
    hardening_report APPLIED "javascript-dependencies" "no known-vulnerable jQuery/jQuery UI/Bootstrap/moment copies under /var/www/html"
    return 0
  fi
  if [[ "$patched" -gt 0 ]]; then
    hardening_report APPLIED "javascript-dependencies" "${patched} legacy jQuery file(s) received API-compatible security backports (CVE-2015-9251, CVE-2019-11358, CVE-2020-11022/11023)"
  fi
  if [[ "$failed" -gt 0 ]]; then
    hardening_report FAILED "javascript-dependencies" "${failed} jQuery file(s) could not be backported safely; originals kept"
  fi
  if [[ "$reported" -gt 0 ]]; then
    hardening_report PENDING "javascript-dependencies" "${reported} other vulnerable library file(s) need vendor/module updates; see ${inventory}"
  fi
  return 0
}

external_script_allowed() {
  local host="$1" allow entry
  allow="$(hardening_setting automasapi_external_script_allow "")"
  for entry in ${allow//,/ }; do
    [[ "$host" == "$entry" || "$host" == *".${entry}" ]] && return 0
  done
  return 1
}

external_script_inventory() {
  local out="${HARDENING_DIR}/external-scripts.latest" raw file line host
  raw="$(run_bounded 120 grep -RIinoE --include='*.tpl' --include='*.html' --include='*.htm' --include='*.php' \
    --exclude-dir=templates_c --exclude-dir=cache --exclude-dir="$(basename "${PUBLIC_ROOT:-pbxapi}")" \
    '<script[^>]+src=["'"'"']?(https?:)?//[^"'"'"' >]+' /var/www/html 2>/dev/null || true)"
  : >"$out"
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    file="${line%%:*}"
    host="$(sed -E 's#.*src=["'"'"']?(https?:)?//([^/"'"'"' >:]+).*#\2#I' <<<"$line")"
    [[ "$host" =~ ^[A-Za-z0-9.-]+$ ]] || continue
    case "$host" in localhost|127.0.0.1) continue ;; esac
    if external_script_allowed "$host"; then
      printf 'allowed|%s|%s\n' "$host" "$file" >>"$out"
    else
      printf 'external|%s|%s\n' "$host" "$file" >>"$out"
    fi
  done <<<"$raw"
  sort -u -o "$out" "$out"
  chmod 0600 "$out"
  return 0
}

external_script_remove() {
  local file host tmp
  [[ -n "${PHP_BIN:-}" ]] || return 1
  while IFS='|' read -r _ host file; do
    [[ -f "$file" ]] || continue
    case "$file" in *.tpl|*.html|*.htm) ;; *) continue ;; esac
    hardening_preserve_original "$file" || continue
    tmp="$(mktemp "${file}.automas.XXXXXX")"
    if "$PHP_BIN" -r '
      $file = $argv[1]; $host = $argv[2];
      $text = file_get_contents($file);
      if ($text === false) { exit(2); }
      $re = "#<script\\b[^>]*\\bsrc=[\"\x27]?(?:https?:)?//" . preg_quote($host, "#") . "[^>]*>\\s*</script>#i";
      $out = preg_replace($re, "<!-- automas: external script from " . $host . " removed -->", $text);
      if ($out === null) { exit(3); }
      file_put_contents($argv[3], $out);' "$file" "$host" "$tmp" 2>/dev/null; then
      cat "$tmp" >"$file"
    fi
    rm -f -- "$tmp"
  done < <(grep '^external|' "${HARDENING_DIR}/external-scripts.latest")
  return 0
}

external_script_controls() {
  local count hosts
  hardening_prepare_state
  external_script_inventory
  count="$(grep -c '^external|' "${HARDENING_DIR}/external-scripts.latest" || true)"
  if [[ "${count:-0}" == 0 ]]; then
    hardening_report APPLIED "external-scripts" "no unapproved third-party <script src> references in web templates"
    return 0
  fi
  hosts="$(awk -F'|' '$1=="external" {print $2}' "${HARDENING_DIR}/external-scripts.latest" | sort -u | paste -sd, -)"
  if hardening_approved external-scripts.removal; then
    external_script_remove
    external_script_inventory
    count="$(grep -c '^external|' "${HARDENING_DIR}/external-scripts.latest" || true)"
    hardening_report APPLIED "external-scripts" "removed approved template references to ${hosts}; ${count:-0} non-template reference(s) remain for review"
  else
    hardening_report PENDING "external-scripts" "${count} reference(s) to ${hosts}; approve removal with --remove-external-scripts or allow with automasapi_external_script_allow"
  fi
  return 0
}

# ---------------------------------------------------------------------------
# AMI and MariaDB trusted access
# ---------------------------------------------------------------------------

service_allowlist_sync_from_config() {
  local service raw file entry normalized
  ensure_independent_ip_lists
  for service in ami mariadb; do
    raw="$(hardening_setting "automasapi_${service}_trusted_ips" "")"
    [[ -n "$raw" ]] || continue
    file="$(service_ip_list_file "$service")"
    for entry in ${raw//,/ }; do
      normalized="$(normalize_ip_entry "$entry" 2>/dev/null || true)"
      if [[ -z "$normalized" ]]; then
        log "WARNING: ignored invalid ${service} trusted address ${entry}"
        continue
      fi
      if ! grep -Fxq "$normalized" "$file" 2>/dev/null; then
        printf '%s\n' "$normalized" >>"$file"
      fi
    done
    chmod 0600 "$file"
  done
  return 0
}

mariadb_port_detected() {
  local port=""
  if command -v ss >/dev/null 2>&1; then
    port="$(ss -ltnp 2>/dev/null | awk '/users:\(\("(mysqld|mariadbd)"/ {n = split($4, a, ":"); print a[n]; exit}' || true)"
  fi
  if [[ ! "$port" =~ ^[0-9]+$ ]]; then
    port="$(cat /etc/my.cnf /etc/my.cnf.d/*.cnf 2>/dev/null | awk '
      /^[[:space:]]*\[/ {s = tolower($0); gsub(/[][[:space:]]/, "", s); in_server = (s=="mysqld" || s=="server" || s=="mariadb" || s ~ /^mariadb-/); next}
      in_server && /^[[:space:]]*port[[:space:]]*=/ {v = $0; sub(/^[^=]*=[[:space:]]*/, "", v); sub(/[[:space:]].*$/, "", v); p = v}
      END {print p}' || true)"
  fi
  [[ "$port" =~ ^[0-9]+$ ]] || port=3306
  printf '%s\n' "$port"
}

service_current_peers() {
  local service="$1" port="$2" out
  if command -v ss >/dev/null 2>&1; then
    out="$(ss -tn state established "( sport = :${port} )" 2>/dev/null || true)"
    awk 'NR>1 && NF>=4 {a = $NF; sub(/:[0-9]+$/, "", a); gsub(/^\[|\]$/, "", a); sub(/^::ffff:/, "", a); print a}' <<<"$out"
  fi
  if [[ "$service" == ami ]] && command -v asterisk >/dev/null 2>&1; then
    out="$(run_bounded 10 asterisk -rx 'manager show connected' 2>/dev/null || true)"
    awk '$2 ~ /^[0-9.]+$|:/ && $2 !~ /^IP/ {print $2}' <<<"$out"
  fi
  return 0
}

observe_admin_service_peers() {
  local spec service port file now ip tmp
  now="$(date +%s)"
  for spec in "ami|$(ami_port_detected)" "mariadb|$(mariadb_port_detected)"; do
    service="${spec%%|*}"
    port="${spec#*|}"
    file="${STATE_DIR}/observed-${service}-peers"
    touch "$file"
    while IFS= read -r ip; do
      [[ -n "$ip" ]] || continue
      case "$ip" in 127.*|::1|localhost) continue ;; esac
      normalize_ip_entry "$ip" >/dev/null 2>&1 || continue
      printf '%s %s\n' "$ip" "$now" >>"$file"
    done < <(service_current_peers "$service" "$port" | sort -u)
    tmp="$(mktemp "${file}.XXXXXX")"
    awk -v cutoff=$((now - 2592000)) '
      NF == 2 && $2 ~ /^[0-9]+$/ {if ($2 > last[$1]) last[$1] = $2}
      END {for (i in last) if (last[i] >= cutoff) print i, last[i]}' "$file" | sort -k2,2nr | awk 'NR<=500' >"$tmp"
    mv -f -- "$tmp" "$file"
    chmod 0600 "$file"
  done
  return 0
}

service_unlisted_peers() {
  local service="$1" file ip covered entry
  local -a entries=()
  file="${STATE_DIR}/observed-${service}-peers"
  [[ -s "$file" ]] || return 0
  mapfile -t entries < <(collect_service_ips "$service" | awk 'NF && !seen[$0]++')
  while read -r ip _; do
    [[ -n "$ip" ]] || continue
    covered=0
    for entry in "${entries[@]}"; do
      if ip_entry_covers "$ip" "$entry" 2>/dev/null; then
        covered=1
        break
      fi
    done
    if [[ "$covered" == 0 ]]; then
      printf '%s\n' "$ip"
    fi
  done <"$file"
}

apply_network_restrictions_if_approved() {
  local report="${1:-/dev/null}" service unlisted blocked=0
  service_allowlist_sync_from_config
  if network_restrictions_approved; then
    observe_admin_service_peers
    for service in ami mariadb; do
      unlisted="$(service_unlisted_peers "$service" | paste -sd, - || true)"
      if [[ -n "$unlisted" ]]; then
        blocked=1
        hardening_report PENDING "network-restrictions-${service}" "active remote peers missing from the ${service} allowlist: ${unlisted}; add with automasapi-ctl security allow ${service} add ADDRESS"
      fi
    done
    if [[ "$blocked" == 1 ]]; then
      printf 'NETWORK_RESTRICTIONS_DEFERRED\n' >>"$report"
      log "Network restrictions deferred so active AMI/MariaDB integrations are not cut off"
      return 0
    fi
  fi
  apply_network_restrictions_if_approved_prehardening "$@"
}

ami_conf_files() {
  local f
  for f in /etc/asterisk/manager.conf /etc/asterisk/manager_custom.conf; do
    if [[ -f "$f" ]]; then printf '%s\n' "$f"; fi
  done
}

ami_open_permit_users() {
  local f
  while IFS= read -r f; do
    awk '
      /^[[:space:]]*\[/ {s = $0; gsub(/[][[:space:]]/, "", s); sub(/\(.*$/, "", s); next}
      s != "" && s != "general" && /^[[:space:]]*permit[[:space:]]*=[[:space:]]*(0\.0\.0\.0\/(0\.0\.0\.0|0)|::\/0)[[:space:]]*(;.*)?$/ {print s}' "$f"
  done < <(ami_conf_files)
}

ami_permit_entries() {
  local entry
  printf '%s\n' "permit=127.0.0.1/255.255.255.255"
  while IFS= read -r entry; do
    case "$entry" in
      127.0.0.1|::1|''|'#'*) continue ;;
    esac
    if [[ "$entry" == */* ]]; then
      printf 'permit=%s\n' "$entry"
    elif [[ "$entry" == *:* ]]; then
      printf 'permit=%s/128\n' "$entry"
    else
      printf 'permit=%s/32\n' "$entry"
    fi
  done < <(collect_service_ips ami | awk 'NF && !seen[$0]++')
}

ami_local_login_ok() {
  local port user secret line ok=1 fd i
  port="$(ami_port_detected)"
  user="$(issabel_value amiadminuser 2>/dev/null || true)"
  [[ -n "$user" ]] || user=admin
  secret="$(issabel_value amiadminpwd 2>/dev/null || true)"
  [[ -n "$secret" ]] || return 0
  run_bounded 5 bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1"' _ "$port" >/dev/null 2>&1 || return 1
  exec {fd}<>"/dev/tcp/127.0.0.1/${port}" 2>/dev/null || return 1
  printf 'Action: Login\r\nUsername: %s\r\nSecret: %s\r\nEvents: off\r\n\r\n' "$user" "$secret" >&"$fd" 2>/dev/null || true
  for i in $(seq 1 20); do
    IFS= read -r -t 3 line <&"$fd" || break
    if [[ "$line" == "Response: Success"* ]]; then ok=0; break; fi
    if [[ "$line" == "Response: Error"* ]]; then break; fi
  done
  printf 'Action: Logoff\r\n\r\n' >&"$fd" 2>/dev/null || true
  exec {fd}>&-
  return "$ok"
}

apply_ami_user_acl_if_approved() {
  local report="${1:-/dev/null}" users unlisted snap f permits tmp
  users="$(ami_open_permit_users | sort -u | paste -sd, - || true)"
  [[ -n "$users" ]] || return 0
  if ! ami_hardening_approved; then
    hardening_report PENDING "ami-user-acl" "AMI users ${users} accept any source address; approve --apply-ami-hardening after confirming approved-ami-ips"
    return 0
  fi
  if ! service_ip_list_ready ami; then
    hardening_report PENDING "ami-user-acl" "AMI users ${users} accept any source address; add trusted AMI addresses first"
    return 0
  fi
  observe_admin_service_peers
  unlisted="$(service_unlisted_peers ami | paste -sd, - || true)"
  if [[ -n "$unlisted" ]]; then
    hardening_report PENDING "ami-user-acl" "active AMI peers ${unlisted} are not in approved-ami-ips; ACL not changed"
    return 0
  fi
  permits="$(ami_permit_entries)"
  snap="$(hardening_new_snapshot)"
  while IFS= read -r f; do
    hardening_snapshot_file "$snap" "$f"
    hardening_preserve_original "$f"
    tmp="$(mktemp "${f}.automas.XXXXXX")"
    awk -v permits="$permits" '
      BEGIN {n = split(permits, p, "\n")}
      /^[[:space:]]*\[/ {s = $0; gsub(/[][[:space:]]/, "", s); sub(/\(.*$/, "", s)}
      s != "" && s != "general" && /^[[:space:]]*permit[[:space:]]*=[[:space:]]*(0\.0\.0\.0\/(0\.0\.0\.0|0)|::\/0)[[:space:]]*(;.*)?$/ {
        print "deny=0.0.0.0/0.0.0.0"
        print "deny=::/0"
        for (i = 1; i <= n; i++) if (p[i] != "") print p[i]
        next
      }
      {print}' "$f" >"$tmp"
    cat "$tmp" >"$f"
    rm -f -- "$tmp"
  done < <(ami_conf_files)
  run_bounded 15 asterisk -rx 'manager reload' >/dev/null 2>&1 || true
  sleep 1
  if ! ami_local_login_ok; then
    hardening_restore_snapshot "$snap"
    run_bounded 15 asterisk -rx 'manager reload' >/dev/null 2>&1 || true
    rm -rf -- "$snap"
    hardening_report FAILED "ami-user-acl" "local AMI login failed after the change; manager ACLs restored"
    return 1
  fi
  rm -rf -- "$snap"
  printf 'AMI_USER_ACL_APPLIED %s\n' "$users" >>"$report"
  hardening_report APPLIED "ami-user-acl" "AMI users ${users} limited to localhost and approved-ami-ips; credentials and dialplan unchanged"
  return 0
}

apply_ami_bind_if_approved() {
  if declare -F apply_ami_bind_if_approved_prehardening >/dev/null 2>&1; then
    apply_ami_bind_if_approved_prehardening "$@"
  fi
  if [[ -f /etc/asterisk/manager.conf ]]; then
    apply_ami_user_acl_if_approved "${1:-/dev/null}" || true
  fi
  return 0
}

mariadb_exposure_review() {
  local bind
  bind="$(cat /etc/my.cnf /etc/my.cnf.d/*.cnf 2>/dev/null | awk -F= 'tolower($1) ~ /^[[:space:]]*bind-address[[:space:]]*$/ {gsub(/[[:space:]]/, "", $2); v = $2} END {print v}' || true)"
  if [[ -z "$bind" || "$bind" == 0.0.0.0 || "$bind" == "::" || "$bind" == "*" ]]; then
    if service_ip_list_ready mariadb; then
      hardening_report PENDING "mariadb-exposure" "listens on ${bind:-all interfaces}; approved-mariadb-ips enforced by firewall once network restrictions are approved (bind change needs a restart and is not automated)"
    else
      hardening_report PENDING "mariadb-exposure" "listens on ${bind:-all interfaces}; add trusted MariaDB clients with automasapi-ctl security allow mariadb add ADDRESS"
    fi
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Authentication success/failure audit (no credentials, tokens or key fingerprints)
# ---------------------------------------------------------------------------

auth_audit_read_new() {
  local file="$1" key="$2" max="${3:-52428800}" state inode size off="" prev_inode=""
  state="${HARDENING_DIR}/authaudit.${key}.offset"
  [[ -f "$file" && -r "$file" ]] || return 0
  inode="$(stat -c %i "$file" 2>/dev/null || echo 0)"
  size="$(stat -c %s "$file" 2>/dev/null || echo 0)"
  if [[ -f "$state" ]]; then
    read -r prev_inode off <"$state" || true
  fi
  if [[ ! "$off" =~ ^[0-9]+$ ]]; then
    off=$(( size > 1048576 ? size - 1048576 : 0 ))
  elif [[ "$prev_inode" != "$inode" || "$off" -gt "$size" ]]; then
    off=0
  fi
  if (( size - off > max )); then
    off=$((size - max))
  fi
  if (( size > off )); then
    { tail -c +"$((off + 1))" "$file" 2>/dev/null | head -c "$((size - off))"; } || true
  fi
  printf '%s %s\n' "$inode" "$size" >"$state"
  return 0
}

auth_known_users() {
  {
    getent passwd 2>/dev/null | awk -F: '$3 == 0 || ($3 >= 1000 && $3 < 60000) {print $1}'
    issabel_value amiadminuser 2>/dev/null || true
    hardening_setting automasapi_auth_user ""
    ami_conf_files | while IFS= read -r f; do
      awk '/^[[:space:]]*\[/ {s = $0; gsub(/[][[:space:]]/, "", s); sub(/\(.*$/, "", s); if (s != "general" && s != "") print s}' "$f"
    done
    if command -v sqlite3 >/dev/null 2>&1 && [[ -f /var/www/db/acl.db ]]; then
      run_bounded 10 sqlite3 /var/www/db/acl.db 'SELECT name FROM acl_user' 2>/dev/null || true
    fi
  } | awk 'NF && $0 ~ /^[A-Za-z0-9._@-]{1,64}$/' | sort -u | paste -sd, -
}

auth_audit_parse() {
  local service="$1" known="$2"
  awk -v svc="$service" -v known="$known" -v now="$(date -Is)" '
    BEGIN {nk = split(known, k, ","); for (i = 1; i <= nk; i++) isknown[k[i]] = 1}
    function clean(v) { gsub(/[^A-Za-z0-9._:@\/+-]/, "_", v); return substr(v, 1, 64) }
    function label(u) { gsub(/["\047]/, "", u); return (u in isknown) ? clean(u) : "<unlisted>" }
    function emit(result, user, ip, detail) {
      gsub(/^\[|\]$|[.,;]$/, "", ip); sub(/^::ffff:/, "", ip)
      if (result == "success" && (ip == "127.0.0.1" || ip == "::1") && svc == "ami") { local_ok++; return }
      printf "%s service=%s result=%s user=%s ip=%s detail=%s\n", now, svc, result, label(user), clean(ip), clean(detail)
    }
    function after(word,    j) { for (j = 1; j < NF; j++) if ($j == word) return $(j + 1); return "" }
    svc == "ssh" && / sshd\[/ {
      for (i = 1; i <= NF; i++) {
        if ($i == "Accepted") { emit("success", $(i + 3), after("from"), $(i + 1)); break }
        if ($i == "Failed" && $(i + 2) == "for") {
          u = ($(i + 3) == "invalid" && $(i + 4) == "user") ? $(i + 5) : $(i + 3)
          emit("failure", u, after("from"), $(i + 1)); break
        }
        if ($i == "Invalid" && $(i + 1) == "user") { emit("failure", $(i + 2), after("from"), "invalid_user"); break }
      }
    }
    svc == "ami" && /Manager .* logged on from/ { u = $0; sub(/^.*Manager \047?/, "", u); sub(/\047? logged on.*$/, "", u); emit("success", u, after("from"), "manager_login") }
    svc == "ami" && /failed to authenticate as/ {
      u = $0; sub(/^.*authenticate as \047?/, "", u); sub(/\047.*$/, "", u); ip = ""
      for (i = 1; i < NF; i++) if ($(i + 1) == "failed") ip = $i
      emit("failure", u, ip, "manager_login")
    }
    svc == "ami" && /tried to authenticate with nonexistent user/ {
      ip = ""; for (i = 1; i < NF; i++) if ($(i + 1) == "tried") ip = $i
      emit("failure", "", ip, "nonexistent_user")
    }
    svc == "gui" && /LOGIN/ {
      line = tolower($0)
      r = (line ~ /(fail|incorrect|denied|invalid|reject)/) ? "failure" : ((line ~ /(successful|accepted|success)/) ? "success" : "")
      if (r != "") {
        u = after("LOGIN"); if (u == "incorrect") u = after("incorrect"); sub(/:$/, "", u)
        emit(r, u, after("from"), "issabel_gui")
      }
    }
    svc == "api" && /AutomasAPI type=authentication_(success|failure)/ {
      r = ($0 ~ /type=authentication_success/) ? "success" : "failure"
      ip = $0; sub(/^.* ip=/, "", ip); sub(/ .*$/, "", ip)
      u = ""; if (match($0, /"user":"[^"]*"/)) { u = substr($0, RSTART + 8, RLENGTH - 9) }
      d = ""; if (match($0, /"(method|reason)":"[^"]*"/)) { d = substr($0, RSTART, RLENGTH); sub(/^"[a-z]+":"/, "", d); sub(/"$/, "", d) }
      if (u ~ /^unknown:[0-9a-f]+$/) { printf "%s service=api result=%s user=%s ip=%s detail=%s\n", now, r, u, clean(ip), clean(d) }
      else emit(r, u, ip, d)
    }
    END { if (local_ok > 0) printf "%s service=%s result=success user=<local> ip=127.0.0.1 detail=local_logins_count_%d\n", now, svc, local_ok }'
}

collect_auth_audit() {
  local known tmp ssh_since successes failures threshold summary
  hardening_enabled automasapi_auth_audit 1 || return 0
  hardening_prepare_state
  known="$(auth_known_users)"
  tmp="$(mktemp "${HARDENING_DIR}/authaudit.XXXXXX")"
  if [[ -f /var/log/secure ]]; then
    auth_audit_read_new /var/log/secure ssh | auth_audit_parse ssh "$known" >>"$tmp" || true
  elif command -v journalctl >/dev/null 2>&1; then
    ssh_since="$(cat "${HARDENING_DIR}/authaudit.ssh.since" 2>/dev/null || true)"
    [[ "$ssh_since" =~ ^[0-9]+$ ]] || ssh_since=$(( $(date +%s) - 3600 ))
    run_bounded 60 journalctl -q --no-pager -o short -t sshd --since "@${ssh_since}" 2>/dev/null \
      | auth_audit_parse ssh "$known" >>"$tmp" || true
    date +%s >"${HARDENING_DIR}/authaudit.ssh.since"
  fi
  auth_audit_read_new /var/log/issabel/audit.log gui | auth_audit_parse gui "$known" >>"$tmp" || true
  if [[ -f /var/log/asterisk/full ]]; then
    auth_audit_read_new /var/log/asterisk/full ami | auth_audit_parse ami "$known" >>"$tmp" || true
  else
    auth_audit_read_new /var/log/asterisk/messages ami | auth_audit_parse ami "$known" >>"$tmp" || true
  fi
  auth_audit_read_new "${LOG_ROOT}/security.log" api | auth_audit_parse api "$known" >>"$tmp" || true
  if [[ -s "$tmp" ]]; then
    cat "$tmp" >>"$AUTH_AUDIT_LOG"
  fi
  touch "$AUTH_AUDIT_LOG"
  chown root:root "$AUTH_AUDIT_LOG" 2>/dev/null || true
  chmod 0600 "$AUTH_AUDIT_LOG"
  successes="$(grep -c 'result=success' "$tmp" || true)"
  failures="$(grep -c 'result=failure' "$tmp" || true)"
  summary="$(awk '{for (i = 1; i <= NF; i++) if ($i ~ /^(service|result)=/) {split($i, a, "="); key = key a[2] "_"} c[key]++; key = ""} END {for (x in c) printf "%s%d ", x, c[x]}' "$tmp")"
  rm -f -- "$tmp"
  printf 'last=%s successes=%s failures=%s %s\n' "$(date -Is)" "${successes:-0}" "${failures:-0}" "$summary" >"${HARDENING_DIR}/auth-audit.latest"
  threshold="$(hardening_setting automasapi_auth_audit_alert_threshold 100)"
  [[ "$threshold" =~ ^[0-9]+$ ]] || threshold=100
  if [[ "${failures:-0}" -ge "$threshold" && "$threshold" -gt 0 ]]; then
    log "WARNING: ${failures} authentication failures since the last run; see ${AUTH_AUDIT_LOG}"
    send_security_alert "Automas monitor: ${failures} authentication failures on $(hostname 2>/dev/null || echo host) since the last run" || true
  fi
  cap_log_file "$AUTH_AUDIT_LOG" 10485760
  return 0
}

# ---------------------------------------------------------------------------
# Orchestration
# ---------------------------------------------------------------------------

apply_audit_remediation_phase() {
  HARDENING_PKG_DIR="${1:-${HARDENING_PKG_DIR:-}}"
  hardening_prepare_state
  hardening_step privileged-file-ownership secure_privileged_installer_files
  if hardening_disabled; then
    hardening_report PENDING "audit-remediation" "rolled back by operator; re-enable with automasapi-ctl security hardening apply --confirm"
    return 0
  fi
  printf '%s\n' "$(firewall_backend_detail)" >"${HARDENING_DIR}/firewall.effective"
  hardening_step auditd-persistent auditd_status_report
  hardening_step service-allowlists service_allowlist_sync_from_config
  hardening_step mariadb-exposure mariadb_exposure_review
  hardening_step security-advisories advisory_install_phase
  hardening_step web-security-headers apply_web_security_controls
  hardening_step modsecurity apply_modsecurity_detection
  hardening_step javascript-dependencies apply_js_dependency_controls
  hardening_step external-scripts external_script_controls
  hardening_step fail2ban-api-ports align_fail2ban_api_jail
  hardening_step auth-audit collect_auth_audit
  hardening_step privileged-file-ownership secure_privileged_installer_files
  date -Is >"${HARDENING_DIR}/applied"
  return 0
}

apply_host_security_controls() {
  HARDENING_PKG_DIR="${1:-}"
  if declare -F apply_host_security_controls_prehardening >/dev/null 2>&1; then
    apply_host_security_controls_prehardening "$@"
  fi
  apply_audit_remediation_phase "${1:-}"
  return 0
}

configure_security_monitor() {
  if declare -F configure_security_monitor_prehardening >/dev/null 2>&1; then
    configure_security_monitor_prehardening "$@"
  fi
  local unit
  for unit in /etc/systemd/system/automasapi-security.service /etc/systemd/system/automasapi-security.timer; do
    if [[ -f "$unit" ]]; then
      chown root:root "$unit" 2>/dev/null || true
      chmod 0644 "$unit" 2>/dev/null || true
    fi
  done
  return 0
}

hardening_monitor() {
  HARDENING_CONTEXT=monitor
  hardening_prepare_state
  hardening_step privileged-file-ownership secure_privileged_installer_files
  hardening_step auditd-monitoring ensure_auditd_monitoring
  hardening_step audit-summary summarize_audit_events
  hardening_step auth-audit collect_auth_audit
  hardening_step service-peers observe_admin_service_peers
  hardening_step security-advisories advisory_monitor
  hardening_step modsecurity-log modsecurity_monitor
  if ! hardening_disabled; then
    printf '%s\n' "$(firewall_backend_detail)" >"${HARDENING_DIR}/firewall.effective"
    hardening_step web-security-headers apply_web_security_controls
    hardening_step javascript-dependencies apply_js_dependency_controls
  fi
  cap_log_file "${LOG_ROOT}/csp-report.log" 1048576
  HARDENING_CONTEXT=install
  return 0
}

run_security_monitor() {
  if declare -F run_security_monitor_prehardening >/dev/null 2>&1; then
    run_security_monitor_prehardening "$@"
  fi
  hardening_monitor
  return 0
}

hardening_health_checks() {
  local fail=0 offenders expected loaded ports jail_ports pending tracked
  if [[ "$(id -u)" -eq 0 ]]; then
    HARDENING_CONTEXT=monitor secure_privileged_installer_files >/dev/null 2>&1 || true
  fi
  offenders="$(privileged_ownership_offenders)"
  if [[ -z "$offenders" ]]; then
    echo "PASS  privileged installer ownership"
  else
    echo "FAIL  privileged installer ownership ($(wc -l <<<"$offenders" | tr -d ' ') path(s) not root-owned or group/world writable)"
    fail=1
  fi
  if command -v auditctl >/dev/null 2>&1 && [[ -f "$AUDIT_RULES_FILE" ]]; then
    expected="$(grep -c '^-[wa] ' "$AUDIT_RULES_FILE" 2>/dev/null || true)"
    loaded="$(auditd_loaded_rule_count)"
    if [[ "${loaded:-0}" -ge "${expected:-1}" ]]; then
      echo "PASS  auditd rules loaded (${loaded})"
    else
      echo "WARN  auditd rules loaded ${loaded:-0}/${expected:-0}"
    fi
  else
    echo "INFO  auditd rules not installed"
  fi
  ports="$(detect_ssh_ports | paste -sd, -)"
  echo "INFO  ssh ports ${ports}"
  echo "INFO  firewall $(firewall_backend_detail)"
  if [[ -f "$FAIL2BAN_SSHD_JAIL" ]]; then
    jail_ports="$(awk -F= '$1 ~ /^port/ {gsub(/[[:space:]]/, "", $2); print $2}' "$FAIL2BAN_SSHD_JAIL")"
    if [[ "$jail_ports" == "$ports" ]]; then
      echo "PASS  fail2ban sshd ports"
    else
      echo "WARN  fail2ban sshd ports ${jail_ports:-unset} (detected ${ports})"
    fi
  fi
  if [[ -f "${APACHE_CONF_DIR:-/etc/httpd/conf.d}/${HEADERS_CONF_NAME}" ]]; then
    echo "PASS  web security headers configured"
  else
    echo "INFO  web security headers not configured"
  fi
  if [[ -f "${APACHE_CONF_DIR:-/etc/httpd/conf.d}/${MODSEC_CONF_NAME}" ]]; then
    echo "INFO  modsecurity $(awk '$1=="SecRuleEngine" {print $2; exit}' "${APACHE_CONF_DIR:-/etc/httpd/conf.d}/${MODSEC_CONF_NAME}")"
  else
    echo "INFO  modsecurity not configured"
  fi
  if [[ -f "${HARDENING_DIR}/advisories.available" ]]; then
    pending="$(awk -F'|' '{print $1}' "${HARDENING_DIR}/advisories.available" | sort -u | wc -l | tr -d ' ')"
    if [[ "$pending" == 0 ]]; then echo "PASS  security advisories"; else echo "WARN  ${pending} security advisories pending"; fi
  fi
  if [[ -f "${HARDENING_DIR}/tracked-advisories.latest" ]]; then
    while IFS= read -r tracked; do
      [[ -n "$tracked" ]] && echo "INFO  advisory ${tracked}"
    done <"${HARDENING_DIR}/tracked-advisories.latest"
  fi
  if [[ -f "${HARDENING_DIR}/js-inventory.latest" ]]; then
    pending="$(grep -c '^vulnerable|' "${HARDENING_DIR}/js-inventory.latest" || true)"
    if [[ "${pending:-0}" == 0 ]]; then echo "PASS  javascript dependencies"; else echo "WARN  ${pending} vulnerable jQuery file(s) without backport"; fi
  fi
  if hardening_disabled; then
    echo "WARN  audit remediation rolled back by operator"
  fi
  return "$fail"
}

run_health_checks() {
  local rc=0
  run_health_checks_prehardening "$@" || rc=$?
  hardening_health_checks || rc=1
  return "$rc"
}

# ---------------------------------------------------------------------------
# Backup, rollback, status and config keys
# ---------------------------------------------------------------------------

hardening_managed_files() {
  local conf_dir="${APACHE_CONF_DIR:-/etc/httpd/conf.d}"
  printf '%s\n' "${conf_dir}/${HEADERS_CONF_NAME}" "${conf_dir}/${MODSEC_CONF_NAME}" "$PHP_SECURITY_INI" \
    "$AUDIT_RULES_FILE" "$FAIL2BAN_SSHD_JAIL" /etc/fail2ban/jail.d/automasapi.local
}

write_backup() {
  write_backup_prehardening "$@"
  local dest="$1" path
  local -a list=()
  while IFS= read -r path; do
    if [[ -f "$path" ]]; then
      list+=("${path#/}")
    fi
  done < <(hardening_managed_files)
  if [[ "${#list[@]}" -gt 0 && -d "$dest" ]]; then
    tar -C / -czf "${dest}/hardening-config.tgz" "${list[@]}" 2>/dev/null || true
    chmod 0600 "${dest}/hardening-config.tgz" 2>/dev/null || true
  fi
  return 0
}

hardening_rollback() {
  local with_packages="${1:-0}" existed path stored file id dir
  hardening_prepare_state
  log "Rolling back Automas audit-remediation controls"
  if [[ -f "${HARDENING_DIR}/js-inventory.latest" ]]; then
    while IFS='|' read -r _ _ _ file _; do
      [[ -f "$file" ]] && js_strip_backport "$file"
    done < <(grep '^backported|' "${HARDENING_DIR}/js-inventory.latest" || true)
  fi
  while IFS='|' read -r existed path; do
    [[ -n "$path" ]] || continue
    case "$path" in *.js) continue ;; esac
    stored="${HARDENING_ORIGINALS}/files/$(hardening_key_for_path "$path")"
    if [[ "$existed" == 1 && -f "$stored" ]]; then
      cp -a "$stored" "$path"
    elif [[ "$existed" == 0 ]]; then
      rm -f -- "$path"
    fi
  done <"${HARDENING_ORIGINALS}/manifest"
  if [[ -f "${HARDENING_DIR}/modsecurity.installed" ]]; then
    if [[ "$with_packages" == 1 ]]; then
      run_bounded 300 "$(advisory_pkg_mgr)" -y -q remove mod_security_crs mod_security >/dev/null 2>&1 || true
      rm -f -- "${HARDENING_DIR}/modsecurity.installed"
    elif rpm -q mod_security >/dev/null 2>&1; then
      # The vendor mod_security.conf enables blocking; keep the engine off while the package stays.
      modsecurity_write_off_conf "${APACHE_CONF_DIR:-/etc/httpd/conf.d}/${MODSEC_CONF_NAME}"
    fi
  fi
  if [[ "$with_packages" == 1 ]]; then
    for dir in "${HARDENING_DIR}"/patches/*; do
      [[ -f "${dir}/applied" && -f "${dir}/id" ]] || continue
      id="$(tr -d '[:space:]' <"${dir}/id")"
      advisory_rollback "$id" || true
    done
  fi
  webroot_reload || log "WARNING: Apache reload after rollback failed; run apachectl configtest"
  php_runtime_reload || true
  if command -v augenrules >/dev/null 2>&1 && ! auditd_rules_immutable; then
    augenrules --load >/dev/null 2>&1 || true
  fi
  fail2ban_reload_checked || true
  if [[ -f /etc/asterisk/manager.conf ]] && command -v asterisk >/dev/null 2>&1; then
    run_bounded 15 asterisk -rx 'manager reload' >/dev/null 2>&1 || true
  fi
  : >"${HARDENING_ORIGINALS}/manifest"
  date -Is >"${HARDENING_DIR}/rolled-back"
  log "Audit-remediation controls rolled back. Re-enable with: automasapi-ctl security hardening apply --confirm"
  return 0
}

ensure_missing_config_keys() {
  if declare -F ensure_missing_config_keys_prehardening >/dev/null 2>&1; then
    ensure_missing_config_keys_prehardening "$@"
  fi
  local conf="${CONFIG_ROOT}/automasapi.conf" pair
  [[ -f "$conf" ]] || return 0
  for pair in \
    "automasapi_advisory_autopatch=1" \
    "automasapi_advisory_auto_packages=${DEFAULT_AUTO_PATCH_PACKAGES}" \
    "automasapi_tracked_advisories=${DEFAULT_TRACKED_ADVISORIES}" \
    "automasapi_advisory_protected_packages=" \
    "automasapi_scanner_findings=" \
    "automasapi_modsecurity=detect" \
    "automasapi_modsecurity_audit_log_max_mb=50" \
    "automasapi_session_samesite=Lax" \
    "automasapi_frame_options=SAMEORIGIN" \
    "automasapi_csp_report_only=1" \
    "automasapi_csrf_origin_check=report" \
    "automasapi_hsts=0" \
    "automasapi_ami_trusted_ips=" \
    "automasapi_mariadb_trusted_ips=" \
    "automasapi_js_backports=1" \
    "automasapi_external_script_allow=" \
    "automasapi_auth_audit=1" \
    "automasapi_auth_audit_alert_threshold=100"; do
    if ! grep -Eq "^${pair%%=*}=" "$conf"; then
      printf '%s\n' "$pair" >>"$conf"
    fi
  done
  return 0
}

security_status() {
  if declare -F security_status_prehardening >/dev/null 2>&1; then
    security_status_prehardening
  fi
  local f
  echo "remediation:    $( hardening_disabled && echo 'rolled back' || { [[ -f "${HARDENING_DIR}/applied" ]] && echo "applied $(cat "${HARDENING_DIR}/applied")" || echo 'not applied'; } )"
  if [[ -f "${HARDENING_DIR}/advisories.available" ]]; then
    echo "advisories:     $(awk -F'|' '{print $1}' "${HARDENING_DIR}/advisories.available" | sort -u | wc -l | tr -d ' ') pending (scanned $(cat "${HARDENING_DIR}/advisories.scanned" 2>/dev/null || echo unknown))"
  fi
  if [[ -f "${HARDENING_DIR}/tracked-advisories.latest" ]]; then
    while IFS= read -r f; do echo "tracked:        ${f}"; done <"${HARDENING_DIR}/tracked-advisories.latest"
  fi
  f="${APACHE_CONF_DIR:-/etc/httpd/conf.d}/${MODSEC_CONF_NAME}"
  echo "modsecurity:    $( [[ -f "$f" ]] && awk '$1=="SecRuleEngine" {print $2; exit}' "$f" || echo 'not configured' ) (setting $(modsecurity_mode))"
  echo "web_headers:    $( [[ -f "${APACHE_CONF_DIR:-/etc/httpd/conf.d}/${HEADERS_CONF_NAME}" ]] && echo configured || echo 'not configured' ); csrf origin check $(csrf_origin_mode)"
  [[ -f "${HARDENING_DIR}/auditd.status" ]] && echo "auditd:         $(cat "${HARDENING_DIR}/auditd.status")"
  [[ -f "${HARDENING_DIR}/audit-summary.latest" ]] && echo "audit_summary:  $(cat "${HARDENING_DIR}/audit-summary.latest")"
  [[ -f "${HARDENING_DIR}/auth-audit.latest" ]] && echo "auth_audit:     $(cat "${HARDENING_DIR}/auth-audit.latest")"
  if [[ -f "${HARDENING_DIR}/js-inventory.latest" ]]; then
    echo "javascript:     $(cut -d'|' -f1 "${HARDENING_DIR}/js-inventory.latest" | sort | uniq -c | awk '{printf "%s=%s ", $2, $1}')"
  fi
  for f in ami mariadb; do
    [[ -f "${STATE_DIR}/observed-${f}-peers" ]] && echo "${f}_peers:     $(awk '{print $1}' "${STATE_DIR}/observed-${f}-peers" | paste -sd, -)"
  done
  return 0
}

firewall_status() {
  if declare -F firewall_status_prehardening >/dev/null 2>&1; then
    firewall_status_prehardening
  fi
  echo "effective:      $(firewall_backend_detail)"
  if [[ -f "$FAIL2BAN_SSHD_JAIL" ]]; then
    echo "fail2ban_sshd:  $(grep -E '^(port|banaction)' "$FAIL2BAN_SSHD_JAIL" | tr -s ' ' | paste -sd' ' -)"
  fi
  return 0
}

print_security_change_report() {
  if declare -F print_security_change_report_prehardening >/dev/null 2>&1; then
    print_security_change_report_prehardening
  fi
  echo "  Advisory patching: automasapi-ctl security patch --advisory ID --confirm (protected PBX packages always excluded)"
  echo "  ModSecurity block: --enable-modsecurity-blocking after reviewing ${MODSEC_AUDIT_LOG}"
  echo "  CSRF enforcement:  --apply-csrf-enforcement after reviewing /var/log/httpd/automas-csrf.log"
  echo "  External scripts:  --remove-external-scripts after reviewing ${HARDENING_DIR}/external-scripts.latest"
  echo "  AMI user ACLs:     --apply-ami-hardening once approved-ami-ips covers every observed AMI client"
}

# ---------------------------------------------------------------------------
# automasapi-ctl entry points (additive subcommands)
# ---------------------------------------------------------------------------

security_advisories_cli() {
  local refresh=0 line id severity nevra
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --refresh) refresh=1; shift ;;
      *) die "Usage: automasapi-ctl security advisories [--refresh]" ;;
    esac
  done
  advisory_pkg_mgr >/dev/null 2>&1 || die "dnf/yum is not available on this host"
  if [[ "$(id -u)" -eq 0 ]]; then
    hardening_prepare_state
    if [[ "$refresh" == 1 ]]; then advisory_refresh_metadata 1 || true; fi
    advisory_scan || die "updateinfo query failed"
    record_tracked_advisories
    evaluate_scanner_findings
  fi
  [[ -f "${HARDENING_DIR}/advisories.available" ]] || die "No advisory scan recorded yet; run as root"
  echo "Pending security advisories (scanned $(cat "${HARDENING_DIR}/advisories.scanned" 2>/dev/null || echo unknown)):"
  if [[ ! -s "${HARDENING_DIR}/advisories.available" ]]; then
    echo "  none"
  else
    while IFS= read -r id; do
      severity="$(awk -F'|' -v id="$id" '$1==id {print $2; exit}' "${HARDENING_DIR}/advisories.available")"
      nevra="$(advisory_available_packages "$id" | sort -u | paste -sd' ' -)"
      printf '  %-22s %-16s policy=%-28s %s\n' "$id" "$severity" "$(advisory_policy_for "$id")" "$nevra"
    done < <(awk -F'|' '{print $1}' "${HARDENING_DIR}/advisories.available" | sort -u)
  fi
  echo "Tracked advisories:"
  if [[ -s "${HARDENING_DIR}/tracked-advisories.latest" ]]; then
    while IFS= read -r line; do echo "  ${line}"; done <"${HARDENING_DIR}/tracked-advisories.latest"
  else
    echo "  none"
  fi
  if [[ -s "${HARDENING_DIR}/scanner-findings.latest" ]]; then
    echo "Scanner findings (vendor backport evidence from rpm changelog):"
    while IFS= read -r line; do echo "  ${line}"; done <"${HARDENING_DIR}/scanner-findings.latest"
  fi
  echo "Policy: auto = allowlisted (${DEFAULT_AUTO_PATCH_PACKAGES} by default) and applied on install/update;"
  echo "        approval = automasapi-ctl security patch --advisory ID --confirm; protected = manual maintenance window only."
}

security_patch_cli() {
  local id="" confirm=0 rollback=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --advisory) id="${2:-}"; shift 2 ;;
      --confirm) confirm=1; shift ;;
      --rollback) rollback=1; shift ;;
      *) die "Usage: automasapi-ctl security patch --advisory ID [--rollback] [--confirm]" ;;
    esac
  done
  advisory_id_valid "$id" || die "Provide --advisory ID (for example RLSA-2026:121604)"
  hardening_prepare_state
  if [[ "$rollback" == 1 ]]; then
    [[ "$confirm" == 1 ]] || die "Rollback reinstalls the previous package builds. Re-run with --confirm"
    advisory_rollback "$id"
    return $?
  fi
  advisory_scan || die "updateinfo query failed"
  if [[ -z "$(advisory_available_packages "$id")" ]]; then
    echo "${id}: $(advisory_status "$id"); nothing to install"
    return 0
  fi
  echo "${id}: $(advisory_available_packages "$id" | sort -u | paste -sd' ' -)"
  echo "policy: $(advisory_policy_for "$id")"
  if [[ "$confirm" != 1 ]]; then
    echo "Dry run. PHP, Asterisk, Issabel, MariaDB, httpd, OpenSSH, glibc, systemd and kernel packages are always excluded,"
    echo "and no service is restarted. Apply with: automasapi-ctl security patch --advisory ${id} --confirm"
    return 0
  fi
  advisory_apply "$id" approved
}

security_hardening_cli() {
  local action="${1:-status}" confirm=0 packages=0
  shift || true
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --confirm) confirm=1; shift ;;
      --packages) packages=1; shift ;;
      *) die "Usage: automasapi-ctl security hardening status|apply|rollback [--packages] [--confirm]" ;;
    esac
  done
  case "$action" in
    status)
      security_status
      ;;
    apply)
      [[ "$(id -u)" -eq 0 ]] || die "This command must run as root"
      [[ "$confirm" == 1 ]] || die "Re-run with --confirm to apply the audit-remediation controls"
      rm -f -- "${HARDENING_DIR}/rolled-back"
      security_report_reset
      configure_auditd_watches || true
      sync_fail2ban_ssh_ports || true
      apply_audit_remediation_phase "$SHARE_ROOT"
      print_security_change_report
      ;;
    rollback)
      [[ "$(id -u)" -eq 0 ]] || die "This command must run as root"
      [[ "$confirm" == 1 ]] || die "Re-run with --confirm. Add --packages to also remove ModSecurity and undo advisory patches"
      hardening_rollback "$packages"
      ;;
    *) die "Usage: automasapi-ctl security hardening status|apply|rollback [--packages] [--confirm]" ;;
  esac
}

security_allow_cli() {
  local service="${1:-}" action="${2:-list}" key current entry normalized file
  shift 2 || true
  case "$service" in ami|mariadb) ;; *) die "Usage: automasapi-ctl security allow ami|mariadb list|add|remove [ADDRESS...]" ;; esac
  key="automasapi_${service}_trusted_ips"
  file="$(service_ip_list_file "$service")"
  case "$action" in
    list)
      echo "configured (${key}): $(hardening_setting "$key" "" | tr ',' ' ')"
      echo "approved list (${file}):"
      grep -Ev '^[[:space:]]*(#|$)' "$file" 2>/dev/null | sed 's/^/  /' || true
      echo "observed remote peers:"
      awk '{print "  " $1 " last_seen=" strftime("%Y-%m-%dT%H:%M:%S", $2)}' "${STATE_DIR}/observed-${service}-peers" 2>/dev/null || true
      ;;
    add|remove)
      [[ "$(id -u)" -eq 0 ]] || die "This command must run as root"
      [[ $# -gt 0 ]] || die "Provide at least one IPv4/IPv6 address or CIDR"
      ensure_independent_ip_lists
      current="$(hardening_setting "$key" "" | tr ',' '\n' | awk 'NF')"
      for entry in "$@"; do
        normalized="$(normalize_ip_entry "$entry")" || die "Invalid address or CIDR: ${entry}"
        if [[ "$action" == add ]]; then
          current="$(printf '%s\n%s\n' "$current" "$normalized" | awk 'NF && !seen[$0]++')"
          grep -Fxq "$normalized" "$file" 2>/dev/null || printf '%s\n' "$normalized" >>"$file"
          echo "Added ${service}: ${normalized}"
        else
          current="$(printf '%s\n' "$current" | grep -Fxv "$normalized" || true)"
          sed -i "\\#^${normalized//./\\.}\$#d" "$file"
          echo "Removed ${service}: ${normalized} (existing firewall accept rules stay until restrictions are re-applied)"
        fi
      done
      set_config_key "$key" "$(printf '%s\n' "$current" | awk 'NF' | paste -sd, -)"
      chmod 0600 "$file"
      if [[ "$action" == add ]] && network_restrictions_approved; then
        apply_network_restrictions_if_approved "${STATE_DIR}/host-audit.latest" || true
      fi
      ;;
    *) die "Usage: automasapi-ctl security allow ami|mariadb list|add|remove [ADDRESS...]" ;;
  esac
}

security_audit_cli() {
  [[ "$(id -u)" -eq 0 ]] || die "This command must run as root"
  HARDENING_CONTEXT=monitor
  hardening_prepare_state
  ensure_auditd_monitoring
  summarize_audit_events
  collect_auth_audit
  HARDENING_CONTEXT=install
  echo "audit:      $(cat "${HARDENING_DIR}/audit-summary.latest" 2>/dev/null || echo 'no summary')"
  echo "auth:       $(cat "${HARDENING_DIR}/auth-audit.latest" 2>/dev/null || echo 'no summary')"
  echo "logs:       ${AUDIT_SUMMARY_LOG} ${AUTH_AUDIT_LOG}"
  echo "raw events: ausearch -k automasapi-accounts (or another automasapi-* key) -i"
}
