# Automas API operational security helpers. Sourced after install-security.sh.
# Non-disruptive corrections apply automatically. Network, credential and SSH
# changes remain approval-gated with lockout protection and rollback.
# shellcheck shell=bash

SECURITY_REPORT_FILE="${STATE_DIR}/security-changes.report"

if declare -F detect_ssh_port >/dev/null 2>&1; then
  eval "$(declare -f detect_ssh_port | sed '1s/^detect_ssh_port/detect_ssh_port_legacy/')"
fi
if declare -F detect_firewall_backend >/dev/null 2>&1; then
  eval "$(declare -f detect_firewall_backend | sed '1s/^detect_firewall_backend/detect_firewall_backend_legacy/')"
fi
if declare -F apply_firewall_hardening >/dev/null 2>&1; then
  eval "$(declare -f apply_firewall_hardening | sed '1s/^apply_firewall_hardening/apply_firewall_hardening_legacy/')"
fi
if declare -F configure_fail2ban >/dev/null 2>&1; then
  eval "$(declare -f configure_fail2ban | sed '1s/^configure_fail2ban/configure_fail2ban_legacy/')"
fi
if declare -F apply_network_restrictions_if_approved >/dev/null 2>&1; then
  eval "$(declare -f apply_network_restrictions_if_approved | sed '1s/^apply_network_restrictions_if_approved/apply_network_restrictions_if_approved_legacy/')"
fi
if declare -F apply_ssh_hardening_if_approved >/dev/null 2>&1; then
  eval "$(declare -f apply_ssh_hardening_if_approved | sed '1s/^apply_ssh_hardening_if_approved/apply_ssh_hardening_if_approved_legacy/')"
fi
if declare -F backup_firewall_state >/dev/null 2>&1; then
  eval "$(declare -f backup_firewall_state | sed '1s/^backup_firewall_state/backup_firewall_state_legacy/')"
fi
if declare -F restore_firewall_state >/dev/null 2>&1; then
  eval "$(declare -f restore_firewall_state | sed '1s/^restore_firewall_state/restore_firewall_state_legacy/')"
fi
if declare -F firewall_status >/dev/null 2>&1; then
  eval "$(declare -f firewall_status | sed '1s/^firewall_status/firewall_status_legacy/')"
fi
if declare -F security_status >/dev/null 2>&1; then
  eval "$(declare -f security_status | sed '1s/^security_status/security_status_legacy/')"
fi
if declare -F apply_privilege_security_phase >/dev/null 2>&1; then
  eval "$(declare -f apply_privilege_security_phase | sed '1s/^apply_privilege_security_phase/apply_privilege_security_phase_legacy/')"
fi
if declare -F detect_security_recurrence >/dev/null 2>&1; then
  eval "$(declare -f detect_security_recurrence | sed '1s/^detect_security_recurrence/detect_security_recurrence_legacy/')"
fi

security_report_reset() {
  mkdir -p "$STATE_DIR"
  {
    echo "Automas security change report"
    echo "generated=$(date -Is 2>/dev/null || date)"
  } >"$SECURITY_REPORT_FILE"
  chmod 0600 "$SECURITY_REPORT_FILE"
}

security_report() {
  local status="$1" item="$2" detail="${3:-}"
  mkdir -p "$STATE_DIR"
  [[ -f "$SECURITY_REPORT_FILE" ]] || security_report_reset
  printf '%s %s%s\n' "$status" "$item" "${detail:+ $detail}" >>"$SECURITY_REPORT_FILE"
  case "$status" in
    APPLIED) log "APPLIED: ${item}${detail:+ — $detail}" ;;
    PENDING) log "PENDING: ${item}${detail:+ — $detail}" ;;
    FAILED) log "FAILED: ${item}${detail:+ — $detail}" ;;
    SKIPPED) log "SKIPPED: ${item}${detail:+ — $detail}" ;;
  esac
}

print_security_change_report() {
  echo
  echo "Security changes"
  if [[ -f "$SECURITY_REPORT_FILE" ]]; then
    awk 'NR>2 {print}' "$SECURITY_REPORT_FILE"
  else
    echo "  (no report recorded)"
  fi
  echo
  echo "Approval-gated actions remain pending until an operator confirms them:"
  echo "  SSH hardening:     --apply-ssh-hardening after a named administrator session is verified"
  echo "  Network limits:    --apply-network-restrictions with independent SSH/AMI/MariaDB allowlists"
  echo "  MariaDB root@%:    --apply-mariadb-hardening after dependency inventory"
  echo "  AMI bind/permit:   included with network restrictions, or --apply-ami-hardening"
}

sshd_effective_config() {
  if command -v sshd >/dev/null 2>&1; then
    sshd -T 2>/dev/null && return 0
  fi
  return 1
}

collect_sshd_config_files() {
  local file inc
  printf '%s\n' /etc/ssh/sshd_config
  for file in /etc/ssh/sshd_config.d/*.conf /etc/ssh/sshd_config.d/*; do
    [[ -f "$file" ]] && printf '%s\n' "$file"
  done
  if [[ -f /etc/ssh/sshd_config ]]; then
    while IFS= read -r inc; do
      for file in $inc; do
        [[ -f "$file" ]] && printf '%s\n' "$file"
        for inc in $file; do
          [[ -f "$inc" ]] && printf '%s\n' "$inc"
        done
      done
    done < <(awk 'BEGIN{IGNORECASE=1} $1=="Include" { $1=""; print }' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/* 2>/dev/null)
  fi
}

detect_ssh_ports() {
  local ports="" port file listen
  if sshd_effective_config >/dev/null 2>&1; then
    ports="$(sshd_effective_config | awk 'tolower($1)=="port" && $2 ~ /^[0-9]+$/ {print $2}')"
    listen="$(sshd_effective_config | awk 'tolower($1)=="listenaddress" {print $2}')"
    while IFS= read -r port; do
      [[ "$port" == *:* ]] || continue
      port="${port##*:}"
      port="${port//]/}"
      [[ "$port" =~ ^[0-9]+$ ]] && ports="${ports}"$'\n'"${port}"
    done <<<"$listen"
  fi
  while IFS= read -r file; do
    [[ -f "$file" ]] || continue
    ports="${ports}"$'\n'"$(awk 'BEGIN{IGNORECASE=1} $1=="Port" && $2 ~ /^[0-9]+$/ {print $2}' "$file")"
    ports="${ports}"$'\n'"$(awk 'BEGIN{IGNORECASE=1} $1=="ListenAddress" {print $2}' "$file" | awk -F: 'NF>1 {gsub(/]/,"",$NF); print $NF}')"
  done < <(collect_sshd_config_files | awk 'NF && !seen[$0]++')
  if command -v ss >/dev/null 2>&1; then
    ports="${ports}"$'\n'"$(ss -lntp 2>/dev/null | awk '/sshd/ {
      for (i=1; i<=NF; i++) if ($i ~ /:[0-9]+$/) { split($i, a, ":"); print a[length(a)] }
    }')"
  fi
  ports="$(printf '%s\n' $ports | awk 'NF && $1 ~ /^[0-9]+$/ && $1+0>0 && $1+0<65536 {print $1}' | sort -n | uniq)"
  if [[ -z "$ports" ]]; then
    ports="22"
  fi
  printf '%s\n' "$ports"
}

detect_ssh_port() {
  local ports first
  ports="$(detect_ssh_ports)"
  first="${ports%%$'\n'*}"
  printf '%s\n' "${first:-22}"
}

ssh_port_is_listening() {
  local port
  while IFS= read -r port; do
    port_is_listening tcp "$port" && return 0
  done < <(detect_ssh_ports)
  return 1
}

iptables_is_nft_compat() {
  command -v iptables >/dev/null 2>&1 || return 1
  iptables -V 2>/dev/null | grep -qi 'nf_tables'
}

nftables_service_active() {
  command -v systemctl >/dev/null 2>&1 || return 1
  systemctl is-active nftables >/dev/null 2>&1
}

detect_firewall_backend() {
  if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    echo firewalld
    return 0
  fi
  if nftables_service_active && command -v nft >/dev/null 2>&1 && nft list ruleset >/dev/null 2>&1; then
    echo nftables
    return 0
  fi
  if command -v iptables >/dev/null 2>&1 && iptables -S >/dev/null 2>&1; then
    echo iptables
    return 0
  fi
  if command -v nft >/dev/null 2>&1 && nft list ruleset 2>/dev/null | grep -q 'table '; then
    if iptables_is_nft_compat && command -v iptables >/dev/null 2>&1 && iptables -S >/dev/null 2>&1; then
      echo iptables
      return 0
    fi
    echo nftables
    return 0
  fi
  echo none
}

iptables_cmd_for_family() {
  local family="$1"
  if [[ "$family" == ipv6 ]]; then
    command -v ip6tables >/dev/null 2>&1 && printf '%s\n' ip6tables && return 0
    return 1
  fi
  printf '%s\n' iptables
}

iptables_rule_exists() {
  local bin="$1" proto="$2" port="$3"
  "$bin" -C INPUT -p "$proto" --dport "$port" -j ACCEPT >/dev/null 2>&1
}

iptables_ensure_accept_family() {
  local family="$1" proto="$2" port="$3" bin
  bin="$(iptables_cmd_for_family "$family")" || return 0
  "$bin" -S INPUT >/dev/null 2>&1 || return 0
  iptables_rule_exists "$bin" "$proto" "$port" && return 0
  "$bin" -I INPUT -p "$proto" --dport "$port" -j ACCEPT
}

iptables_ensure_accept() {
  local proto="$1" port="$2"
  iptables_ensure_accept_family ipv4 "$proto" "$port"
  iptables_ensure_accept_family ipv6 "$proto" "$port" || true
}

nft_rule_present() {
  local proto="$1" port="$2"
  nft list ruleset 2>/dev/null | grep -Eq "(${proto} dport ${port}|dport ${port}.*${proto}).*accept|${proto} dport ${port} accept"
}

nft_ensure_accept() {
  local proto="$1" port="$2"
  nft_rule_present "$proto" "$port" && return 0
  if nft list chain inet filter input >/dev/null 2>&1; then
    nft add rule inet filter input "$proto" dport "$port" accept
  elif nft list chain ip filter INPUT >/dev/null 2>&1; then
    nft add rule ip filter INPUT "$proto" dport "$port" accept
    if nft list chain ip6 filter INPUT >/dev/null 2>&1; then
      nft add rule ip6 filter INPUT "$proto" dport "$port" accept >/dev/null 2>&1 || true
    fi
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
      if command -v ip6tables >/dev/null 2>&1; then
        ip6tables -C INPUT -p udp --dport "${start}:${end}" -j ACCEPT >/dev/null 2>&1 \
          || ip6tables -I INPUT -p udp --dport "${start}:${end}" -j ACCEPT >/dev/null 2>&1 || true
      fi
      ;;
    nftables)
      nft list ruleset 2>/dev/null | grep -q "${start}-${end}" && return 0
      if nft list chain inet filter input >/dev/null 2>&1; then
        nft add rule inet filter input udp dport "${start}-${end}" accept
      elif nft list chain ip filter INPUT >/dev/null 2>&1; then
        nft add rule ip filter INPUT udp dport "${start}-${end}" accept
        if nft list chain ip6 filter INPUT >/dev/null 2>&1; then
          nft add rule ip6 filter INPUT udp dport "${start}-${end}" accept >/dev/null 2>&1 || true
        fi
      fi
      ;;
  esac
}

persist_firewall_rules() {
  local backend="$1"
  case "$backend" in
    firewalld)
      firewall-cmd --runtime-to-permanent >/dev/null 2>&1 || true
      ;;
    iptables)
      if [[ -d /etc/sysconfig ]]; then
        if [[ -f /etc/sysconfig/iptables ]] || systemctl is-enabled iptables >/dev/null 2>&1; then
          iptables-save >/etc/sysconfig/iptables 2>/dev/null || true
        fi
        if command -v ip6tables-save >/dev/null 2>&1 && { [[ -f /etc/sysconfig/ip6tables ]] || systemctl is-enabled ip6tables >/dev/null 2>&1; }; then
          ip6tables-save >/etc/sysconfig/ip6tables 2>/dev/null || true
        fi
      fi
      if [[ -d /etc/iptables ]]; then
        iptables-save >/etc/iptables/rules.v4 2>/dev/null || true
        command -v ip6tables-save >/dev/null 2>&1 && ip6tables-save >/etc/iptables/rules.v6 2>/dev/null || true
      fi
      ;;
    nftables)
      if [[ -d /etc/nftables ]]; then
        nft list ruleset >/etc/nftables/automas-running.nft 2>/dev/null || true
      elif [[ -d /etc/sysconfig ]]; then
        nft list ruleset >/etc/sysconfig/automas-nftables.rules 2>/dev/null || true
      fi
      ;;
  esac
}

remove_managed_ssh_allow() {
  local backend="$1" port="$2"
  [[ "$port" =~ ^[0-9]+$ ]] || return 0
  port_is_listening tcp "$port" && return 0
  case "$backend" in
    firewalld)
      firewall-cmd --permanent --remove-port="${port}/tcp" >/dev/null 2>&1 || true
      firewall-cmd --remove-port="${port}/tcp" >/dev/null 2>&1 || true
      if [[ "$port" == 22 ]]; then
        firewall-cmd --permanent --remove-service=ssh >/dev/null 2>&1 || true
        firewall-cmd --remove-service=ssh >/dev/null 2>&1 || true
      fi
      ;;
    iptables)
      while iptables -D INPUT -p tcp --dport "$port" -m comment --comment automas-ssh -j ACCEPT >/dev/null 2>&1; do :; done
      if command -v ip6tables >/dev/null 2>&1; then
        while ip6tables -D INPUT -p tcp --dport "$port" -m comment --comment automas-ssh -j ACCEPT >/dev/null 2>&1; do :; done
      fi
      ;;
    nftables)
      ;;
  esac
}

mark_ssh_allow() {
  local backend="$1" port="$2"
  case "$backend" in
    iptables)
      iptables -C INPUT -p tcp --dport "$port" -m comment --comment automas-ssh -j ACCEPT >/dev/null 2>&1 \
        || iptables -I INPUT -p tcp --dport "$port" -m comment --comment automas-ssh -j ACCEPT >/dev/null 2>&1 \
        || iptables_ensure_accept_family ipv4 tcp "$port"
      if command -v ip6tables >/dev/null 2>&1; then
        ip6tables -C INPUT -p tcp --dport "$port" -m comment --comment automas-ssh -j ACCEPT >/dev/null 2>&1 \
          || ip6tables -I INPUT -p tcp --dport "$port" -m comment --comment automas-ssh -j ACCEPT >/dev/null 2>&1 \
          || iptables_ensure_accept_family ipv6 tcp "$port" || true
      fi
      ;;
    *)
      ensure_port_allowed "$backend" tcp "$port" || true
      ;;
  esac
}

sync_installer_ssh_firewall() {
  local backend="$1" port previous
  backend="${backend:-$(detect_firewall_backend)}"
  [[ "$backend" == none ]] && return 0
  mkdir -p "$STATE_DIR"
  previous=""
  [[ -f "${STATE_DIR}/firewall.managed-ssh-ports" ]] && previous="$(tr '\n' ' ' <"${STATE_DIR}/firewall.managed-ssh-ports")"
  detect_ssh_ports >"${STATE_DIR}/firewall.managed-ssh-ports"
  chmod 0600 "${STATE_DIR}/firewall.managed-ssh-ports"
  while IFS= read -r port; do
    port_is_listening tcp "$port" || continue
    mark_ssh_allow "$backend" "$port"
  done < <(detect_ssh_ports)
  for port in $previous 22; do
    [[ "$port" =~ ^[0-9]+$ ]] || continue
    detect_ssh_ports | grep -qx "$port" && continue
    remove_managed_ssh_allow "$backend" "$port"
  done
  persist_firewall_rules "$backend"
}

sync_fail2ban_ssh_ports() {
  local ports jail
  [[ -d /etc/fail2ban ]] || return 0
  ports="$(detect_ssh_ports | tr '\n' ',' | sed 's/,$//')"
  [[ -n "$ports" ]] || return 0
  mkdir -p /etc/fail2ban/jail.d
  jail=/etc/fail2ban/jail.d/automas-sshd.local
  {
    echo "# Managed by Automas API. SSH protection follows detected sshd ports."
    echo "[sshd]"
    echo "enabled = true"
    echo "port    = ${ports}"
  } >"$jail"
  chmod 0644 "$jail"
  if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client ping >/dev/null 2>&1; then
    fail2ban-client reload >/dev/null 2>&1 || true
  fi
  security_report APPLIED "fail2ban-ssh-ports" "port=${ports}"
}

configure_fail2ban() {
  if declare -F configure_fail2ban_legacy >/dev/null 2>&1; then
    configure_fail2ban_legacy "$@"
  fi
  sync_fail2ban_ssh_ports
}

apply_firewall_hardening() {
  local approve="${1:-0}"
  local backend ssh_port http_port ami sip iax rtp webrtc pjsip previous
  record_service_inventory
  backend="$(detect_firewall_backend)"
  log "Detected firewall backend: ${backend}"
  log "Detected SSH ports: $(detect_ssh_ports | tr '\n' ' ')"
  log "Detected service ports: $(tr '\n' ' ' <"${STATE_DIR}/service-ports")"

  if [[ "$backend" == "none" ]]; then
    if [[ "$approve" != "1" && ! -f "${STATE_DIR}/firewall.approved" ]]; then
      log "No active firewall detected; leaving host firewall state unchanged"
      security_report PENDING "firewall-enable" "no active firewall; enable only with approval"
      return 0
    fi
    if command -v firewall-cmd >/dev/null 2>&1; then
      log "Operator approved enabling firewalld with detected service ports preserved"
      systemctl enable firewalld >/dev/null 2>&1 || true
      systemctl start firewalld >/dev/null 2>&1 || true
      backend="firewalld"
    else
      log "No firewall backend available to enable"
      security_report FAILED "firewall-enable" "no backend available"
      return 0
    fi
  fi

  ami="$(awk -F= '$1=="ami"{print $2}' "${STATE_DIR}/service-ports")"
  sip="$(awk -F= '$1=="sip"{print $2}' "${STATE_DIR}/service-ports")"
  iax="$(awk -F= '$1=="iax"{print $2}' "${STATE_DIR}/service-ports")"
  rtp="$(awk -F= '$1=="rtp"{print $2}' "${STATE_DIR}/service-ports")"

  for http_port in $(detect_http_ports); do
    port_is_listening tcp "$http_port" || continue
    ensure_port_allowed "$backend" tcp "$http_port" || true
  done
  sync_installer_ssh_firewall "$backend"
  if [[ -n "$sip" ]] && { port_is_listening udp "$sip" || port_is_listening tcp "$sip"; }; then
    port_is_listening udp "$sip" && ensure_port_allowed "$backend" udp "$sip" || true
    port_is_listening tcp "$sip" && ensure_port_allowed "$backend" tcp "$sip" || true
  fi
  if [[ -n "$iax" ]] && port_is_listening udp "$iax"; then
    ensure_port_allowed "$backend" udp "$iax" || true
  fi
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

  persist_firewall_rules "$backend"
  if [[ "$backend" == "firewalld" ]]; then
    firewall-cmd --reload >/dev/null 2>&1 || true
  fi
  log "Additive IPv4/IPv6 firewall allows applied for detected SSH/HTTP/HTTPS/SIP/IAX/RTP/WebRTC ports"
  security_report APPLIED "firewall-additive-allows" "backend=${backend} ssh=$(detect_ssh_ports | tr '\n' ',' | sed 's/,$//')"
  if command -v ss >/dev/null 2>&1 && ss -lnt 2>/dev/null | grep -Eq '[:.]5038[[:space:]]'; then
    log "AMI remains a local administrative service and is not opened by the installer"
  fi
}

backup_firewall_state() {
  local backend="$1"
  mkdir -p "${STATE_DIR}/firewall-backup"
  case "$backend" in
    firewalld)
      firewall-cmd --list-all >"${STATE_DIR}/firewall-backup/firewalld.runtime" 2>/dev/null || true
      firewall-cmd --permanent --list-all >"${STATE_DIR}/firewall-backup/firewalld.permanent" 2>/dev/null || true
      if [[ -d /etc/firewalld ]]; then
        rm -rf "${STATE_DIR}/firewall-backup/firewalld-etc"
        cp -a /etc/firewalld "${STATE_DIR}/firewall-backup/firewalld-etc"
      fi
      ;;
    iptables)
      iptables-save >"${STATE_DIR}/firewall-backup/iptables.rules" 2>/dev/null || true
      command -v ip6tables-save >/dev/null 2>&1 && ip6tables-save >"${STATE_DIR}/firewall-backup/ip6tables.rules" 2>/dev/null || true
      ;;
    nftables)
      nft list ruleset >"${STATE_DIR}/firewall-backup/nftables.rules" 2>/dev/null || true
      ;;
  esac
}

restore_firewall_state() {
  local backend="$1"
  case "$backend" in
    firewalld)
      if [[ -d "${STATE_DIR}/firewall-backup/firewalld-etc" ]]; then
        rm -rf /etc/firewalld
        cp -a "${STATE_DIR}/firewall-backup/firewalld-etc" /etc/firewalld
        firewall-cmd --reload >/dev/null 2>&1 || true
        log "WARNING: restored previous firewalld configuration after network restriction failure"
      fi
      ;;
    iptables)
      if [[ -f "${STATE_DIR}/firewall-backup/iptables.rules" ]]; then
        iptables-restore <"${STATE_DIR}/firewall-backup/iptables.rules" >/dev/null 2>&1 || true
      fi
      if [[ -f "${STATE_DIR}/firewall-backup/ip6tables.rules" ]] && command -v ip6tables-restore >/dev/null 2>&1; then
        ip6tables-restore <"${STATE_DIR}/firewall-backup/ip6tables.rules" >/dev/null 2>&1 || true
      fi
      ;;
    nftables)
      if [[ -f "${STATE_DIR}/firewall-backup/nftables.rules" ]]; then
        nft -f "${STATE_DIR}/firewall-backup/nftables.rules" >/dev/null 2>&1 || true
      fi
      ;;
  esac
}

restrict_admin_port_iptables() {
  local port="$1" service="$2" ip bin family
  for family in ipv4 ipv6; do
    bin="$(iptables_cmd_for_family "$family")" || continue
    "$bin" -S INPUT >/dev/null 2>&1 || continue
    while "$bin" -D INPUT -p tcp --dport "$port" -j ACCEPT >/dev/null 2>&1; do :; done
    while IFS= read -r ip; do
      valid_admin_ip_entry "$ip" || continue
      if [[ "$family" == ipv4 && "$ip" == *:* ]]; then continue; fi
      if [[ "$family" == ipv6 && "$ip" != *:* ]]; then continue; fi
      "$bin" -C INPUT -p tcp -s "$ip" --dport "$port" -j ACCEPT >/dev/null 2>&1 \
        || "$bin" -I INPUT -p tcp -s "$ip" --dport "$port" -j ACCEPT
    done < <(collect_service_ips "$service" | awk 'NF && !seen[$0]++')
    "$bin" -C INPUT -p tcp --dport "$port" -j DROP >/dev/null 2>&1 \
      || "$bin" -A INPUT -p tcp --dport "$port" -j DROP
  done
}

restrict_admin_port_nftables() {
  local port="$1" service="$2" ip
  if nft list chain inet filter input >/dev/null 2>&1; then
    while IFS= read -r ip; do
      valid_admin_ip_entry "$ip" || continue
      nft add rule inet filter input ip saddr "$ip" tcp dport "$port" accept >/dev/null 2>&1 \
        || nft add rule inet filter input ip6 saddr "$ip" tcp dport "$port" accept >/dev/null 2>&1 || true
    done < <(collect_service_ips "$service" | awk 'NF && !seen[$0]++')
    nft add rule inet filter input tcp dport "$port" drop >/dev/null 2>&1 || true
  fi
}

ami_port_detected() {
  local port
  port="$(conf_first_value /etc/asterisk/manager.conf port)"
  [[ -z "$port" ]] && port="$(conf_first_value /etc/asterisk/manager.conf bindport)"
  [[ "$port" =~ ^[0-9]+$ ]] || port=5038
  printf '%s\n' "$port"
}

mariadb_port_detected() {
  local port
  port="$(conf_first_value /etc/my.cnf port)"
  [[ "$port" =~ ^[0-9]+$ ]] || port=3306
  printf '%s\n' "$port"
}

apply_network_restrictions_if_approved() {
  local report="$1" backend port service current_ssh ssh_ports
  ensure_independent_ip_lists
  if ! network_restrictions_approved; then
    log "AMI, MariaDB and SSH network restrictions were not applied. Approve only after independent trusted IPs are confirmed: touch ${STATE_DIR}/network.restrictions.approved"
    printf 'NETWORK_RESTRICTIONS_SKIPPED\n' >>"$report"
    security_report PENDING "network-restrictions" "awaiting independent allowlists and --apply-network-restrictions"
    return 0
  fi
  if ! service_ip_list_ready ssh || ! service_ip_list_ready ami || ! service_ip_list_ready mariadb; then
    log "WARNING: network restriction approval present but independent SSH, AMI or MariaDB IP lists are empty; no bind changes applied"
    printf 'NETWORK_RESTRICTIONS_REFUSED\n' >>"$report"
    security_report FAILED "network-restrictions" "independent allowlists incomplete"
    return 0
  fi
  current_ssh=""
  if [[ -n "${SSH_CLIENT:-}" ]]; then
    current_ssh="${SSH_CLIENT%% *}"
  elif [[ -n "${SSH_CONNECTION:-}" ]]; then
    current_ssh="${SSH_CONNECTION%% *}"
  fi
  if [[ -n "$current_ssh" ]]; then
    if ! grep -Ev '^[[:space:]]*(#|$)' "${STATE_DIR}/approved-ssh-ips" 2>/dev/null | grep -Fxq "$current_ssh" \
       && ! grep -Ev '^[[:space:]]*(#|$)' "${STATE_DIR}/approved-admin-ips" 2>/dev/null | grep -Fxq "$current_ssh"; then
      printf '%s\n' "$current_ssh" >>"${STATE_DIR}/approved-ssh-ips"
      chmod 0600 "${STATE_DIR}/approved-ssh-ips"
      log "Added current SSH client ${current_ssh} to the SSH allowlist to prevent lockout"
    fi
  fi
  backend="$(detect_firewall_backend)"
  if [[ "$backend" == "none" ]]; then
    log "WARNING: no active firewall backend; AMI/MariaDB/SSH restrictions were not applied"
    security_report FAILED "network-restrictions" "no active firewall backend"
    return 0
  fi
  backup_firewall_state "$backend"
  while IFS= read -r port; do
    case "$backend" in
      firewalld) restrict_admin_port_firewalld "$port" ssh ;;
      iptables) restrict_admin_port_iptables "$port" ssh ;;
      nftables) restrict_admin_port_nftables "$port" ssh ;;
      *)
        log "WARNING: network restriction backend ${backend} is not applied automatically"
        restore_firewall_state "$backend"
        security_report FAILED "network-restrictions" "unsupported backend ${backend}"
        return 0
        ;;
    esac
  done < <(detect_ssh_ports)
  for spec in "$(mariadb_port_detected)|mariadb" "$(ami_port_detected)|ami"; do
    port="${spec%%|*}"
    service="${spec##*|}"
    case "$backend" in
      firewalld) restrict_admin_port_firewalld "$port" "$service" ;;
      iptables) restrict_admin_port_iptables "$port" "$service" ;;
      nftables) restrict_admin_port_nftables "$port" "$service" ;;
    esac
  done
  persist_firewall_rules "$backend"
  if [[ "$backend" == "firewalld" ]]; then
    firewall-cmd --reload >/dev/null 2>&1 || true
  fi
  if ! ssh_port_is_listening; then
    restore_firewall_state "$backend"
    log "WARNING: restored firewall after SSH listener check failed"
    printf 'NETWORK_RESTRICTIONS_RESTORED\n' >>"$report"
    security_report FAILED "network-restrictions" "SSH listener check failed; previous firewall restored"
    return 0
  fi
  if command -v apachectl >/dev/null 2>&1 && ! apachectl configtest >/dev/null 2>&1; then
    restore_firewall_state "$backend"
    log "WARNING: restored firewall after Apache health check failed"
    printf 'NETWORK_RESTRICTIONS_RESTORED\n' >>"$report"
    security_report FAILED "network-restrictions" "Apache health check failed; previous firewall restored"
    return 0
  fi
  apply_ami_bind_if_approved "$report"
  log "Restricted SSH, MariaDB and AMI to their independent allowlists. API trusted IPs were not granted server administration access. SIP, RTP, WebRTC, HTTP and HTTPS remain open"
  printf 'NETWORK_RESTRICTIONS_APPLIED\n' >>"$report"
  security_report APPLIED "network-restrictions" "ssh/ami/mariadb allowlists enforced"
}

mysql_cli() {
  local sql="$1" rootpw
  rootpw="$(issabel_value mysqlrootpwd)"
  [[ -n "$rootpw" && -n "${MYSQL_BIN:-}" ]] || return 1
  "$MYSQL_BIN" --protocol=socket -uroot -p"$rootpw" -N -e "$sql" 2>/dev/null
}

inventory_mariadb_dependencies() {
  local report="${1:-/dev/null}" user host line
  mkdir -p "$STATE_DIR"
  : >"${STATE_DIR}/mariadb-deps.inventory"
  mysql_cli "SELECT user, host FROM mysql.user;" | while read -r user host; do
    printf 'DB_USER %s@%s\n' "$user" "$host" | tee -a "${STATE_DIR}/mariadb-deps.inventory" >>"$report"
  done
  mysql_cli "SELECT user, host FROM mysql.user WHERE user='root' AND host NOT IN ('localhost','127.0.0.1','::1');" \
    | while read -r user host; do
        printf 'REMOTE_ROOT %s@%s\n' "$user" "$host" | tee -a "${STATE_DIR}/mariadb-deps.inventory" >>"$report"
      done
  mysql_cli "SHOW PROCESSLIST;" | awk 'NR>1 {print "PROCESS "$0}' | head -n 80 | tee -a "${STATE_DIR}/mariadb-deps.inventory" >>"$report" || true
  grep -RIlE 'mysql(root)?pwd|mysqli?://|root@%|3306' /etc/issabel.conf /etc/asterisk /etc/amportal.conf /opt /usr/local /var/www/html 2>/dev/null \
    | head -n 40 | while read -r line; do
        printf 'CONFIG_REF %s\n' "$line" | tee -a "${STATE_DIR}/mariadb-deps.inventory" >>"$report"
      done || true
  chmod 0600 "${STATE_DIR}/mariadb-deps.inventory" 2>/dev/null || true
}

mariadb_remote_root_present() {
  mysql_cli "SELECT COUNT(*) FROM mysql.user WHERE user='root' AND host NOT IN ('localhost','127.0.0.1','::1');" | grep -vq '^0$'
}

mariadb_remote_root_in_use() {
  mysql_cli "SELECT host FROM information_schema.processlist WHERE user='root' AND host NOT LIKE 'localhost%' AND host NOT LIKE '127.0.0.1%' AND host NOT LIKE '::1%';" \
    | grep -q .
}

mariadb_hardening_approved() {
  [[ "${APPLY_MARIADB_HARDENING:-0}" == "1" || -f "${STATE_DIR}/mariadb.hardening.approved" ]]
}

apply_mariadb_hardening_if_approved() {
  local report="$1" host alt_user alt_pass
  inventory_mariadb_dependencies "$report"
  if ! mariadb_remote_root_present; then
    log "MariaDB remote root accounts are not present"
    security_report APPLIED "mariadb-remote-root" "none present"
    return 0
  fi
  log "WARNING: MariaDB remote administrative root grants were found"
  if ! mariadb_hardening_approved; then
    security_report PENDING "mariadb-remote-root" "approve with --apply-mariadb-hardening after reviewing ${STATE_DIR}/mariadb-deps.inventory"
    printf 'MARIADB_REMOTE_ROOT_PENDING\n' >>"$report"
    return 0
  fi
  if mariadb_remote_root_in_use; then
    log "WARNING: a remote root MariaDB session is active; remote root was not removed"
    security_report FAILED "mariadb-remote-root" "remote root session still active"
    return 0
  fi
  mkdir -p "${STATE_DIR}/mariadb-backup"
  mysql_cli "SELECT user, host FROM mysql.user;" >"${STATE_DIR}/mariadb-backup/users.txt" || true
  mysql_cli "SHOW GRANTS FOR 'root'@'localhost';" >"${STATE_DIR}/mariadb-backup/root-localhost.grants" || true
  chmod 0600 "${STATE_DIR}/mariadb-backup/"* 2>/dev/null || true
  while IFS= read -r host; do
    [[ -n "$host" ]] || continue
    alt_user="automas_admin_${host//[^A-Za-z0-9]/_}"
    alt_user="${alt_user:0:32}"
    alt_pass="$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)"
    if grep -RIlE "mysqli?://${host}|host[=:][[:space:]]*${host}|root@${host}" /etc /opt /usr/local 2>/dev/null \
        | grep -vqE 'issabel.conf|install-state|automasapi|mariadb-deps'; then
      mysql_cli "CREATE USER IF NOT EXISTS '${alt_user}'@'${host}' IDENTIFIED BY '${alt_pass}';" \
        || mysql_cli "CREATE USER '${alt_user}'@'${host}' IDENTIFIED BY '${alt_pass}';" || true
      mysql_cli "GRANT SELECT, INSERT, UPDATE, DELETE ON asterisk.* TO '${alt_user}'@'${host}';" || true
      {
        printf 'user=%s\n' "$alt_user"
        printf 'host=%s\n' "$host"
        printf 'password=%s\n' "$alt_pass"
      } >>"${STATE_DIR}/mariadb-backup/alternatives.txt"
      chmod 0600 "${STATE_DIR}/mariadb-backup/alternatives.txt"
      log "Created restricted MariaDB account ${alt_user}@${host} before removing remote root"
    fi
    if ! mysql_cli "DROP USER 'root'@'${host}';"; then
      security_report FAILED "mariadb-remote-root" "unable to drop root@${host}"
      return 0
    fi
    log "Removed MariaDB remote root account root@${host}"
  done < <(mysql_cli "SELECT host FROM mysql.user WHERE user='root' AND host NOT IN ('localhost','127.0.0.1','::1');")
  mysql_cli "FLUSH PRIVILEGES;" >/dev/null || true
  if mysql_cli "SELECT 1" | grep -q 1; then
    security_report APPLIED "mariadb-remote-root" "remote root removed; local administration preserved"
    printf 'MARIADB_REMOTE_ROOT_REMOVED\n' >>"$report"
  else
    security_report FAILED "mariadb-remote-root" "local MariaDB administration check failed"
  fi
}

ami_remote_usage_detected() {
  local port
  port="$(ami_port_detected)"
  if command -v ss >/dev/null 2>&1; then
    ss -tn 2>/dev/null | awk -v p=":${port}" '$0 ~ p {print}' | grep -Evq '127\.0\.0\.1|::1|\[::1\]' && return 0
  fi
  grep -E '^[[:space:]]*permit[[:space:]]*=' /etc/asterisk/manager.conf 2>/dev/null \
    | grep -Evq '127\.0\.0\.1|::1|0\.0\.0\.0/0\.0\.0\.0|permit[[:space:]]*=[[:space:]]*0\.0\.0\.0'
}

ami_bind_is_local() {
  local bind
  bind="$(conf_first_value /etc/asterisk/manager.conf bindaddr)"
  [[ "$bind" == "127.0.0.1" || "$bind" == "::1" || "$bind" == "localhost" ]]
}

ami_hardening_approved() {
  [[ "${APPLY_AMI_HARDENING:-0}" == "1" || -f "${STATE_DIR}/ami.hardening.approved" || network_restrictions_approved ]]
}

inventory_ami_usage() {
  local report="${1:-/dev/null}" port bind
  port="$(ami_port_detected)"
  bind="$(conf_first_value /etc/asterisk/manager.conf bindaddr)"
  printf 'AMI_BIND %s\n' "${bind:-unset}" >>"$report"
  printf 'AMI_PORT %s\n' "$port" >>"$report"
  grep -nE 'bindaddr|permit|deny|enabled' /etc/asterisk/manager.conf 2>/dev/null | head -n 40 >>"$report" || true
  if ami_remote_usage_detected; then
    printf 'AMI_REMOTE_USAGE yes\n' >>"$report"
  else
    printf 'AMI_REMOTE_USAGE no\n' >>"$report"
  fi
}

apply_ami_bind_if_approved() {
  local report="${1:-/dev/null}" bind
  [[ -f /etc/asterisk/manager.conf ]] || return 0
  inventory_ami_usage "$report"
  bind="$(conf_first_value /etc/asterisk/manager.conf bindaddr)"
  if ami_bind_is_local && ! ami_remote_usage_detected; then
    security_report APPLIED "ami-localhost" "already bound locally"
    return 0
  fi
  if ami_remote_usage_detected; then
    if service_ip_list_ready ami && ami_hardening_approved; then
      security_report PENDING "ami-remote-allowlist" "firewall restrictions applied when network approval is present"
    else
      security_report PENDING "ami-remote-access" "remote AMI usage detected; confirm approved-ami-ips before restriction"
    fi
    return 0
  fi
  if ! ami_hardening_approved; then
    security_report PENDING "ami-localhost" "external AMI access unused; approve --apply-ami-hardening or network restrictions to bind localhost"
    return 0
  fi
  cp -a /etc/asterisk/manager.conf "${STATE_DIR}/manager.conf.backup"
  if grep -Eq '^[[:space:]]*bindaddr[[:space:]]*=' /etc/asterisk/manager.conf; then
    sed -i 's/^[[:space:]]*bindaddr[[:space:]]*=.*/bindaddr = 127.0.0.1/' /etc/asterisk/manager.conf
  else
    sed -i '0,/^\[general\]/s//[general]\nbindaddr = 127.0.0.1/' /etc/asterisk/manager.conf
  fi
  if command -v asterisk >/dev/null 2>&1; then
    asterisk -rx 'manager reload' >/dev/null 2>&1 || true
  fi
  if ami_bind_is_local; then
    security_report APPLIED "ami-localhost" "AMI restricted to localhost; credentials unchanged"
    printf 'AMI_LOCALHOST_APPLIED\n' >>"$report"
  else
    cp -a "${STATE_DIR}/manager.conf.backup" /etc/asterisk/manager.conf
    asterisk -rx 'manager reload' >/dev/null 2>&1 || true
    security_report FAILED "ami-localhost" "bind change did not take effect; restored manager.conf"
  fi
}

named_admin_session_verified() {
  local admin="$1"
  [[ -n "$admin" ]] || return 1
  [[ -f "${STATE_DIR}/admin.session.verified" ]] && grep -qx "$admin" "${STATE_DIR}/admin.session.verified" && return 0
  if command -v who >/dev/null 2>&1 && who 2>/dev/null | awk '{print $1}' | grep -qx "$admin"; then
    return 0
  fi
  if command -v ss >/dev/null 2>&1 && ss -tnp 2>/dev/null | grep -q "sshd: ${admin}"; then
    return 0
  fi
  return 1
}

admin_status() {
  local admin
  admin="$(named_admin_with_sudo || true)"
  echo "named_admin:     ${admin:-missing}"
  if [[ -n "$admin" ]]; then
    named_admin_has_approved_key "$admin" && echo "ssh_key:         present" || echo "ssh_key:         missing"
    named_admin_session_verified "$admin" && echo "session:         verified" || echo "session:         not verified"
  fi
  echo "root_console:    preserved"
  echo "sudo_policy:     never granted automatically"
}

admin_prepare() {
  local user="" pubkey="" line
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --user) user="${2:-}"; shift 2 ;;
      --pubkey) pubkey="${2:-}"; shift 2 ;;
      *) die "Usage: automasapi-ctl admin prepare --user NAME --pubkey FILE" ;;
    esac
  done
  if [[ -z "$user" && -t 0 ]]; then
    printf 'Administrator username: '
    read -r user
  fi
  [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "Administrator username is invalid"
  [[ "$user" != root ]] || die "Use a named administrator, not root"
  if [[ -z "$pubkey" && -f "${STATE_DIR}/approved-admin-pubkey" ]]; then
    pubkey="${STATE_DIR}/approved-admin-pubkey"
  fi
  if [[ -z "$pubkey" && -t 0 ]]; then
    printf 'Path to SSH public key: '
    read -r pubkey
  fi
  [[ -f "$pubkey" ]] || die "SSH public key file not found"
  line=""
  while IFS= read -r candidate; do
    line="$candidate"
    break
  done < <(grep -E '^(ssh-|ecdsa-|sk-)' "$pubkey" || true)
  authorized_key_line_valid "$line" || die "SSH public key is not an approved key line"
  if ! getent passwd "$user" >/dev/null 2>&1; then
    useradd -m -s /bin/bash "$user"
    log "Created named administrator ${user} without sudo privileges"
  fi
  mkdir -p "$(getent passwd "$user" | awk -F: '{print $6}')/.ssh"
  local home keys
  home="$(getent passwd "$user" | awk -F: '{print $6}')"
  keys="${home}/.ssh/authorized_keys"
  mkdir -p "${home}/.ssh"
  touch "$keys"
  grep -Fqx "$line" "$keys" || printf '%s\n' "$line" >>"$keys"
  chown -R "${user}:${user}" "${home}/.ssh"
  chmod 0700 "${home}/.ssh"
  chmod 0600 "$keys"
  printf '%s\n' "$user" >"${STATE_DIR}/approved-admin-user"
  cp -a "$pubkey" "${STATE_DIR}/approved-admin-pubkey"
  chmod 0600 "${STATE_DIR}/approved-admin-user" "${STATE_DIR}/approved-admin-pubkey"
  if ! id -nG "$user" 2>/dev/null | grep -Eq '(^|[[:space:]])(wheel|sudo)([[:space:]]|$)'; then
    echo "Account ${user} is prepared with an SSH key and was not granted sudo."
    echo "Grant sudo only after the account is verified, then run: automasapi-ctl admin verify --user ${user}"
  else
    echo "Account ${user} already has sudo and now has the approved SSH key."
  fi
}

admin_verify() {
  local user=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --user) user="${2:-}"; shift 2 ;;
      *) shift ;;
    esac
  done
  [[ -n "$user" ]] || user="$(tr -d '[:space:]' <"${STATE_DIR}/approved-admin-user" 2>/dev/null || true)"
  [[ -n "$user" ]] || user="$(named_admin_with_sudo || true)"
  [[ -n "$user" ]] || die "No named administrator to verify"
  if ! id -nG "$user" 2>/dev/null | grep -Eq '(^|[[:space:]])(wheel|sudo)([[:space:]]|$)'; then
    die "Administrator ${user} does not have sudo. Grant sudo only after verifying the account; sudo is never assigned automatically."
  fi
  named_admin_has_approved_key "$user" || die "Administrator ${user} has no approved SSH key"
  if named_admin_session_verified "$user"; then
    printf '%s\n' "$user" >"${STATE_DIR}/admin.session.verified"
    chmod 0600 "${STATE_DIR}/admin.session.verified"
    echo "Verified working administrator session for ${user}"
    return 0
  fi
  if [[ -t 0 ]]; then
    echo "Open a separate SSH session as ${user} with the approved key, then press Enter."
    read -r _
  fi
  named_admin_session_verified "$user" || die "No separate working session for ${user} was found. Direct root SSH remains enabled."
  printf '%s\n' "$user" >"${STATE_DIR}/admin.session.verified"
  chmod 0600 "${STATE_DIR}/admin.session.verified"
  echo "Verified working administrator session for ${user}"
}

apply_ssh_hardening_if_approved() {
  local report="$1" admin
  if ! ssh_hardening_approved; then
    apply_ssh_hardening_if_approved_legacy "$report"
    security_report PENDING "ssh-hardening" "direct root SSH and password login unchanged"
    return 0
  fi
  admin="$(named_admin_with_sudo || true)"
  if [[ -z "$admin" ]] || ! named_admin_has_approved_key "$admin"; then
    log "WARNING: SSH hardening refused; named administrator key access is not verified"
    printf 'SSH_HARDENING_REFUSED\n' >>"$report"
    security_report FAILED "ssh-hardening" "named administrator key access is not verified"
    return 0
  fi
  if ! named_admin_session_verified "$admin"; then
    log "WARNING: SSH hardening refused; a separate working administrator session was not verified"
    printf 'SSH_HARDENING_REFUSED\n' >>"$report"
    security_report FAILED "ssh-hardening" "separate administrator session not verified"
    return 0
  fi
  apply_ssh_hardening_if_approved_legacy "$report"
  if grep -q 'SSH_HARDENING_APPLIED' "$report"; then
    security_report APPLIED "ssh-hardening" "admin=${admin}"
  elif grep -q 'SSH_HARDENING_RESTORED' "$report"; then
    security_report FAILED "ssh-hardening" "sshd restored after validation failure"
  fi
}

issabel_optional_module_in_use() {
  local kind="$1"
  case "$kind" in
    license)
      if [[ -f /etc/issabel-network/license || -f /var/lib/issabel/network.license || -s /etc/issabel.lic ]]; then
        return 0
      fi
      if command -v rpm >/dev/null 2>&1 && rpm -q issabel-network >/dev/null 2>&1; then
        rpm -ql issabel-network 2>/dev/null | grep -Eiq 'license|lic$' && return 0
        return 1
      fi
      [[ -d /var/www/html/modules/network ]] && return 1
      return 1
      ;;
    monitor)
      if [[ -d /var/www/html/modules/monitoring || -d /var/www/html/modules/callmonitoring ]]; then
        if command -v asterisk >/dev/null 2>&1 && asterisk -rx 'core show channels' 2>/dev/null | grep -qi monitor; then
          return 0
        fi
        mysql_cli "SELECT COUNT(*) FROM asterisk.cdr WHERE recordingfile<>'' LIMIT 1;" | grep -vq '^0$' && return 0
        return 1
      fi
      return 1
      ;;
  esac
  return 1
}

theme_apply_dashboard_cleanup() {
  local dest="$1" license_unused=1 monitor_unused=1
  [[ -d "$dest" ]] || return 0
  if issabel_optional_module_in_use license; then
    license_unused=0
    log "Issabel Network License appears in use; license notifications were preserved"
  else
    log "Unused Issabel Network License notifications will be suppressed in the Automas theme"
  fi
  if issabel_optional_module_in_use monitor; then
    monitor_unused=0
    log "Issabel Monitor appears in use; monitor notifications were preserved"
  else
    log "Unused Issabel Monitor notifications will be suppressed in the Automas theme"
  fi
  mkdir -p "${STATE_DIR}"
  {
    echo "license_unused=${license_unused}"
    echo "monitor_unused=${monitor_unused}"
  } >"${STATE_DIR}/theme.dashboard.flags"
  chmod 0600 "${STATE_DIR}/theme.dashboard.flags"
  if [[ -f "${dest}/_common/index.tpl" ]]; then
    if ! grep -q 'js/automas-dashboard.js' "${dest}/_common/index.tpl"; then
      if grep -q 'js/automas-branding.js' "${dest}/_common/index.tpl"; then
        sed -i 's#js/automas-branding.js"></script>#js/automas-branding.js"></script>\n<script src="{$WEBPATH}themes/{$THEMENAME}/js/automas-dashboard.js"></script>#' "${dest}/_common/index.tpl"
      fi
    fi
    if grep -q 'id="automas-branding"' "${dest}/_common/index.tpl"; then
      sed -i -E 's/ data-license-unused="[01]"//g; s/ data-monitor-unused="[01]"//g' "${dest}/_common/index.tpl"
      sed -i -E "s/data-login=\"[^\"]*\"/& data-license-unused=\"${license_unused}\" data-monitor-unused=\"${monitor_unused}\"/" "${dest}/_common/index.tpl"
    fi
  fi
  security_report APPLIED "theme-dashboard-cleanup" "license_unused=${license_unused} monitor_unused=${monitor_unused}"
}

firewall_status() {
  if declare -F firewall_status_legacy >/dev/null 2>&1; then
    firewall_status_legacy
  fi
  echo "ssh_ports:      $(detect_ssh_ports | tr '\n' ' ')"
  echo "backend_detail: $(iptables_is_nft_compat && echo 'iptables-nft compatibility available' || echo 'native or inactive iptables-nft')"
  echo "ipv6:           managed with IPv4"
}

security_status() {
  if declare -F security_status_legacy >/dev/null 2>&1; then
    security_status_legacy
  fi
  echo "ssh_ports:      $(detect_ssh_ports | tr '\n' ' ')"
  admin_status
  if [[ -f "$SECURITY_REPORT_FILE" ]]; then
    echo "change_report:  ${SECURITY_REPORT_FILE}"
  fi
}

apply_operational_security_phase() {
  local report="${STATE_DIR}/host-audit.latest"
  mkdir -p "$STATE_DIR"
  [[ -f "$report" ]] || : >"$report"
  inventory_mariadb_dependencies "$report"
  inventory_ami_usage "$report"
  apply_mariadb_hardening_if_approved "$report"
  if ! network_restrictions_approved; then
    apply_ami_bind_if_approved "$report"
  fi
  sync_fail2ban_ssh_ports
  if theme_management_wanted 2>/dev/null; then
    local themes_dir dest
    themes_dir="$(detect_issabel_themes_dir || true)"
    dest="${themes_dir:+${themes_dir}/${THEME_NAME}}"
    [[ -n "$dest" && -d "$dest" ]] && theme_apply_dashboard_cleanup "$dest"
  fi
}

apply_privilege_security_phase() {
  security_report_reset
  apply_privilege_security_phase_legacy
  apply_operational_security_phase
  print_security_change_report | while IFS= read -r line; do log "$line"; done
}

detect_security_recurrence() {
  detect_security_recurrence_legacy "$@"
  apply_operational_security_phase
}

if declare -F theme_apply_overlay_files >/dev/null 2>&1; then
  eval "$(declare -f theme_apply_overlay_files | sed '1s/^theme_apply_overlay_files/theme_apply_overlay_files_legacy/')"
fi

theme_apply_overlay_files() {
  local dest="$1"
  theme_apply_overlay_files_legacy "$dest" || return 1
  if [[ -f "${dest}/js/automas-dashboard.js" ]]; then
    :
  elif [[ -f "$(theme_package_dir 2>/dev/null)/js/automas-dashboard.js" ]]; then
    mkdir -p "${dest}/js"
    cp -a "$(theme_package_dir)/js/automas-dashboard.js" "${dest}/js/automas-dashboard.js"
  fi
  theme_apply_dashboard_cleanup "$dest"
}
