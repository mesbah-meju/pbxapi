# Automas API host security phase. Sourced by install-lib.sh.
# Safe containment runs automatically. Disruptive SSH or network changes require approval.
# shellcheck shell=bash

account_files_attrs() {
  lsattr -d /etc/passwd /etc/shadow /etc/group /etc/gshadow 2>/dev/null || true
}

unlock_account_files() {
  if command -v chattr >/dev/null 2>&1; then
    chattr -ia /etc/passwd /etc/shadow /etc/group /etc/gshadow >/dev/null 2>&1 || true
  fi
}

restore_account_files() {
  local saved="${1:-}"
  [[ -n "$saved" && -f "$saved" ]] || return 0
  if command -v chattr >/dev/null 2>&1; then
    while read -r attrs path; do
      [[ -n "$path" ]] || continue
      if [[ "$attrs" == *i* ]]; then chattr +i "$path" >/dev/null 2>&1 || true; fi
      if [[ "$attrs" == *a* ]]; then chattr +a "$path" >/dev/null 2>&1 || true; fi
    done <"$saved"
  fi
}

security_progress() {
  log "PROGRESS: $*"
}

run_bounded() {
  local seconds="$1"
  shift
  if command -v timeout >/dev/null 2>&1; then
    timeout --kill-after=5 "$seconds" "$@"
  else
    "$@"
  fi
}

# Trusted Rocky Linux / Issabel defaults. Matching requires name, UID and home.
# Username, group membership or low UID alone never classify an account as malicious.
trusted_system_account_row() {
  local user="$1"
  case "$user" in
    bin) printf '%s\n' '1|/bin|/sbin/nologin|*' ;;
    daemon) printf '%s\n' '2|/sbin|/sbin/nologin|*' ;;
    adm) printf '%s\n' '3|/var/adm|/sbin/nologin|*' ;;
    lp) printf '%s\n' '4|/var/spool/lpd|/sbin/nologin|*' ;;
    sync) printf '%s\n' '5|/sbin|/bin/sync|*' ;;
    shutdown) printf '%s\n' '6|/sbin|/sbin/shutdown|*' ;;
    halt) printf '%s\n' '7|/sbin|/sbin/halt|*' ;;
    mail) printf '%s\n' '8|/var/spool/mail|/sbin/nologin|*' ;;
    operator) printf '%s\n' '11|/root|/sbin/nologin|*' ;;
    games) printf '%s\n' '12|/usr/games|/sbin/nologin|*' ;;
    ftp) printf '%s\n' '14|/var/ftp|/sbin/nologin|*' ;;
    nobody) printf '%s\n' '65534|/|/sbin/nologin|*' ;;
    dbus) printf '%s\n' '81|/|/sbin/nologin|!!' ;;
    systemd-coredump) printf '%s\n' '999|/|/sbin/nologin|!!' ;;
    systemd-resolve) printf '%s\n' '193|/|/sbin/nologin|!!' ;;
    tss) printf '%s\n' '59|/dev/null|/sbin/nologin|!!' ;;
    polkitd) printf '%s\n' '998|/|/sbin/nologin|!!' ;;
    sssd) printf '%s\n' '997|/|/sbin/nologin|!!' ;;
    chrony) printf '%s\n' '996|/var/lib/chrony|/sbin/nologin|!!' ;;
    sshd) printf '%s\n' '74|/var/empty/sshd|/sbin/nologin|!!' ;;
    unbound) printf '%s\n' '995|/etc/unbound|/sbin/nologin|!!' ;;
    asterisk) printf '%s\n' '994|/var/lib/asterisk|/bin/bash|!!' ;;
    mysql) printf '%s\n' '27|/var/lib/mysql|/sbin/nologin|!!' ;;
    apache) printf '%s\n' '48|/usr/share/httpd|/sbin/nologin|!!' ;;
    nginx) printf '%s\n' '993|/var/lib/nginx|/sbin/nologin|!!' ;;
    radiusd) printf '%s\n' '95|/var/lib/radiusd|/sbin/nologin|!!' ;;
    dhcpd) printf '%s\n' '177|/|/sbin/nologin|!!' ;;
    postfix) printf '%s\n' '89|/var/spool/postfix|/sbin/nologin|!!' ;;
    uucp) printf '%s\n' '10|/var/spool/uucp|/bin/bash|!!' ;;
    festival) printf '%s\n' '992|/|/sbin/nologin|!!' ;;
    saslauth) printf '%s\n' '991|/run/saslauthd|/sbin/nologin|!!' ;;
    mailman) printf '%s\n' '41|/usr/lib/mailman|/sbin/nologin|!!' ;;
    cyrus) printf '%s\n' '76|/var/lib/imap|/sbin/nologin|!!' ;;
    prosody) printf '%s\n' '990|/var/lib/prosody|/sbin/nologin|!!' ;;
    tcpdump) printf '%s\n' '72|/|/sbin/nologin|!!' ;;
    *) return 1 ;;
  esac
}

account_is_trusted_system() {
  local user="$1" uid home row expect_uid expect_home
  [[ "$user" != root ]] || return 1
  getent passwd "$user" >/dev/null 2>&1 || return 1
  row="$(trusted_system_account_row "$user" || true)"
  [[ -n "$row" ]] || return 1
  uid="$(getent passwd "$user" | awk -F: '{print $3}')"
  home="$(getent passwd "$user" | awk -F: '{print $6}')"
  expect_uid="${row%%|*}"
  expect_home="$(printf '%s\n' "$row" | awk -F'|' '{print $2}')"
  [[ "$uid" == "$expect_uid" && "$home" == "$expect_home" && "$uid" != 0 ]] || return 1
  if id -nG "$user" 2>/dev/null | grep -Eq '(^|[[:space:]])(wheel|sudo)([[:space:]]|$)'; then
    return 1
  fi
  return 0
}

account_home_is_dedicated() {
  local home="$1"
  case "$home" in
    /home/?*|/var/lib/asterisk) return 0 ;;
  esac
  return 1
}

restore_shadow_lock_prefix() {
  local user="$1" prefix="$2" tmp current
  [[ -n "$user" && -n "$prefix" ]] || return 0
  current="$(awk -F: -v u="$user" '$1==u {print substr($2,1,1)}' /etc/shadow 2>/dev/null || true)"
  [[ "$current" == "!" || "$current" == "*" ]] || return 0
  tmp="$(mktemp)"
  awk -F: -v u="$user" -v p="$prefix" 'BEGIN{OFS=":"} $1==u {$2=p} {print}' /etc/shadow >"$tmp"
  if [[ -s "$tmp" ]]; then
    cat "$tmp" >/etc/shadow
  fi
  rm -f -- "$tmp"
}

remove_denyusers_name() {
  local user="$1" file tmp
  for file in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    grep -Eq "^[[:space:]]*DenyUsers[[:space:]].*(^|[[:space:]])${user}([[:space:]]|$)" "$file" || continue
    tmp="$(mktemp)"
    awk -v u="$user" '
      $1=="DenyUsers" {
        out=$1
        for (i=2; i<=NF; i++) if ($i != u) out=out " " $i
        if (out != "DenyUsers") print out
        next
      }
      { print }
    ' "$file" >"$tmp"
    if sshd -t -f "$tmp" >/dev/null 2>&1 || [[ "$file" != /etc/ssh/sshd_config ]]; then
      cat "$tmp" >"$file"
    fi
    rm -f -- "$tmp"
  done
}

restore_damaged_system_accounts() {
  local report="${1:-/dev/null}" user row shell prefix current_shell expire
  security_progress "Restoring incorrectly modified system accounts when the trusted profile still matches"
  while IFS=: read -r user _; do
    account_is_trusted_system "$user" || continue
    row="$(trusted_system_account_row "$user")"
    shell="$(printf '%s\n' "$row" | awk -F'|' '{print $3}')"
    prefix="$(printf '%s\n' "$row" | awk -F'|' '{print $4}')"
    current_shell="$(getent passwd "$user" | awk -F: '{print $7}')"
    expire="$(chage -l "$user" 2>/dev/null | awk -F: '/Account expires/{gsub(/^ +/,"",$2); print $2}')"
    if [[ -n "$shell" && "$current_shell" != "$shell" ]]; then
      usermod -s "$shell" "$user" >/dev/null 2>&1 || true
      printf 'SYSTEM_SHELL_RESTORED %s %s -> %s\n' "$user" "$current_shell" "$shell" >>"$report"
      log "Restored default shell for system account ${user}"
    fi
    if [[ -n "$expire" && "$expire" != "never" ]]; then
      chage -E -1 "$user" >/dev/null 2>&1 || true
      printf 'SYSTEM_EXPIRE_RESTORED %s\n' "$user" >>"$report"
      log "Cleared unexpected expiry on system account ${user}"
    fi
    restore_shadow_lock_prefix "$user" "$prefix"
    remove_denyusers_name "$user"
  done </etc/passwd
  return 0
}

root_passwd_line() {
  getent passwd root 2>/dev/null || true
}

disable_ssh_for_account() {
  local user="$1" home deny_file deny_backup
  [[ -n "$user" && "$user" != root ]] || return 0
  [[ "$user" =~ ^[A-Za-z0-9._-]+$ ]] || return 0
  account_is_trusted_system "$user" && return 0
  home="$(getent passwd "$user" | awk -F: '{print $6}')"
  if account_home_is_dedicated "$home" && [[ -f "${home}/.ssh/authorized_keys" ]]; then
    preserve_one_evidence "${home}/.ssh/authorized_keys"
    : >"${home}/.ssh/authorized_keys"
    chown "${user}:${user}" "${home}/.ssh/authorized_keys" 2>/dev/null || true
    chmod 0600 "${home}/.ssh/authorized_keys" 2>/dev/null || true
  fi
  deny_file=/etc/ssh/sshd_config.d/automas-deny-malicious.conf
  deny_backup="${STATE_DIR}/sshd_deny.backup"
  if [[ -d /etc/ssh/sshd_config.d ]]; then
    mkdir -p /etc/ssh/sshd_config.d
    if [[ -f "$deny_file" ]]; then
      cp -a "$deny_file" "$deny_backup"
    else
      : >"$deny_backup"
    fi
    touch "$deny_file"
    chmod 0600 "$deny_file"
    if ! grep -Eq "^[[:space:]]*DenyUsers[[:space:]].*(^|[[:space:]])${user}([[:space:]]|$)" "$deny_file"; then
      if grep -Eq '^[[:space:]]*DenyUsers[[:space:]]' "$deny_file"; then
        sed -i "s/^[[:space:]]*DenyUsers[[:space:]].*/& ${user}/" "$deny_file"
      else
        printf 'DenyUsers %s\n' "$user" >>"$deny_file"
      fi
    fi
    if command -v sshd >/dev/null 2>&1 && ! sshd -t >/dev/null 2>&1; then
      if [[ -s "$deny_backup" ]]; then
        cp -a "$deny_backup" "$deny_file"
      else
        rm -f -- "$deny_file"
      fi
      log "WARNING: restored SSH deny list after validation failed for ${user}"
    fi
  elif [[ -f /etc/ssh/sshd_config ]]; then
    if ! grep -Eq "^[[:space:]]*DenyUsers[[:space:]].*(^|[[:space:]])${user}([[:space:]]|$)" /etc/ssh/sshd_config; then
      cp -a /etc/ssh/sshd_config "${STATE_DIR}/sshd_config.deny.backup"
      printf '\nDenyUsers %s\n' "$user" >>/etc/ssh/sshd_config
      if ! sshd -t >/dev/null 2>&1; then
        cp -a "${STATE_DIR}/sshd_config.deny.backup" /etc/ssh/sshd_config
        log "WARNING: restored sshd_config after DenyUsers validation failed for ${user}"
      fi
    fi
  fi
}

remove_account_sudo_privileges() {
  local user="$1" file tmp
  [[ -n "$user" && "$user" != root ]] || return 0
  gpasswd -d "$user" wheel >/dev/null 2>&1 || true
  gpasswd -d "$user" sudo >/dev/null 2>&1 || true
  command -v visudo >/dev/null 2>&1 || return 0
  for file in /etc/sudoers /etc/sudoers.d/*; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    grep -Eq "^[[:space:]]*${user}[[:space:]]" "$file" || continue
    tmp="$(mktemp)"
    awk -v u="$user" '$1==u { next } { print }' "$file" >"$tmp"
    if visudo -cf "$tmp" >/dev/null 2>&1; then
      cat "$tmp" >"$file"
      chmod 0440 "$file"
      log "Removed sudo privileges for confirmed malicious account ${user} from ${file}"
    else
      log "WARNING: visudo rejected sudo removal for ${user} in ${file}"
    fi
    rm -f -- "$tmp"
  done
}

disable_login_account() {
  local user="$1" reason="$2"
  [[ -n "$user" && "$user" != root ]] || return 0
  getent passwd "$user" >/dev/null 2>&1 || return 0
  if account_is_trusted_system "$user"; then
    log "Preserved legitimate system account ${user}; ${reason} was not applied"
    return 0
  fi
  usermod -L "$user" >/dev/null 2>&1 || true
  passwd -l "$user" >/dev/null 2>&1 || true
  usermod -s /sbin/nologin "$user" >/dev/null 2>&1 || usermod -s /usr/sbin/nologin "$user" >/dev/null 2>&1 || true
  chage -E 1 "$user" >/dev/null 2>&1 || true
  disable_ssh_for_account "$user"
  remove_account_sudo_privileges "$user"
  if sshd -t >/dev/null 2>&1; then
    systemctl reload sshd >/dev/null 2>&1 || systemctl reload ssh >/dev/null 2>&1 || true
  fi
  log "Disabled login, SSH and sudo for ${user}: ${reason}"
}

sudoers_user_has_full_privilege() {
  local user="$1" file
  for file in /etc/sudoers /etc/sudoers.d/*; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    awk -v u="$user" '
      $1==u && $0 ~ /ALL/ && $0 ~ /\(ALL\)/ { found=1 }
      END { exit found ? 0 : 1 }
    ' "$file" && return 0
  done
  return 1
}

account_has_campaign_home() {
  local user="$1" home
  home="$(getent passwd "$user" | awk -F: '{print $6}')"
  account_home_is_dedicated "$home" || return 1
  [[ -d "$home" ]] || return 1
  run_bounded 10 find "$home" -xdev -maxdepth 3 \( -iname '*xmrig*' -o -iname '*kthreadd*' \) 2>/dev/null | grep -q . && return 0
  run_bounded 15 grep -aREq --exclude-dir=quarantine --exclude-dir=evidence-live 'donate\.v2\.xmrig|localhost0\.xyz|Xorg\.X13|kmod-manager' "$home" 2>/dev/null
}

confirm_root_equivalent_account() {
  local user="$1" uid
  [[ "$user" != root ]] || return 1
  getent passwd "$user" >/dev/null 2>&1 || return 1
  uid="$(getent passwd "$user" | awk -F: '{print $3}')"
  # Extra UID 0 is confirmed independently of username.
  if [[ "$uid" == 0 ]]; then
    return 0
  fi
  # Legitimate system and PBX service accounts are never disabled for shared homes,
  # low UID, or campaign files that live outside a dedicated home.
  account_is_trusted_system "$user" && return 1
  account_has_campaign_home "$user" && return 0
  return 1
}

account_needs_review() {
  local user="$1" uid shell home
  getent passwd "$user" >/dev/null 2>&1 || return 1
  uid="$(getent passwd "$user" | awk -F: '{print $3}')"
  shell="$(getent passwd "$user" | awk -F: '{print $7}')"
  home="$(getent passwd "$user" | awk -F: '{print $6}')"
  [[ "$user" == root || "$uid" == 0 ]] && return 1
  account_is_trusted_system "$user" && return 1
  confirm_root_equivalent_account "$user" && return 1
  if [[ "$shell" =~ /(bash|sh)$ ]] && [[ "$home" == /home/* || "$uid" -ge 1000 ]]; then
    return 0
  fi
  if trusted_system_account_row "$user" >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

apply_account_privilege_security() {
  local report="$1" user uid shell saved root_before root_after attrs_file
  root_before="$(root_passwd_line)"
  attrs_file="$(mktemp "${STATE_DIR}/account-attrs.XXXXXXXX")"
  account_files_attrs >"$attrs_file"
  unlock_account_files
  restore_damaged_system_accounts "$report"
  security_progress "Auditing accounts for confirmed UID 0 aliases and dedicated-home campaign evidence"
  while IFS=: read -r user _ uid _ _ _ shell; do
    if [[ "$uid" == 0 && "$user" != root ]]; then
      printf 'UID0_CONFIRMED %s %s\n' "$user" "$shell" >>"$report"
      disable_login_account "$user" "UID 0 is reserved for root"
    elif confirm_root_equivalent_account "$user"; then
      printf 'ROOT_EQUIVALENT %s uid=%s shell=%s\n' "$user" "$uid" "$shell" >>"$report"
      disable_login_account "$user" "confirmed campaign root-equivalent privilege"
    elif account_needs_review "$user"; then
      printf 'ACCOUNT_REVIEW %s uid=%s shell=%s\n' "$user" "$uid" "$shell" >>"$report"
      log "WARNING: account ${user} requires review; not classified as compromised by name, group or UID alone"
    elif account_is_trusted_system "$user"; then
      printf 'SYSTEM_ACCOUNT_PRESERVED %s uid=%s\n' "$user" "$uid" >>"$report"
    fi
  done </etc/passwd
  root_after="$(root_passwd_line)"
  if [[ "$root_before" != "$root_after" ]]; then
    restore_account_files "$attrs_file"
    die "Root account changed unexpectedly during privilege remediation"
  fi
  restore_account_files "$attrs_file"
  rm -f -- "$attrs_file"
  if awk -F: '$3==0 && $1!="root" && $7 !~ /(nologin|false)$/ {found=1} END{exit found?0:1}' /etc/passwd; then
    log "WARNING: extra UID 0 names remain usable; review host-audit.latest"
  else
    log "Only root retains a usable UID 0 login"
  fi
  return 0
}

strip_confirmed_sudoers_file() {
  local file="$1" tmp user uid confirmed=0
  [[ -f "$file" && ! -L "$file" ]] || return 1
  tmp="$(mktemp)"
  cp -a "$file" "$tmp"
  while IFS=: read -r user _; do
    [[ "$user" != root && "$user" != asterisk ]] || continue
    uid="$(getent passwd "$user" | awk -F: '{print $3}')"
    if [[ "$uid" == 0 ]] || { confirm_root_equivalent_account "$user" && sudoers_user_has_full_privilege "$user"; }; then
      awk -v u="$user" '$1==u { next } { print }' "$tmp" >"${tmp}.next"
      mv -f "${tmp}.next" "$tmp"
      confirmed=1
    fi
  done </etc/passwd
  if [[ "$confirmed" != 1 ]]; then
    rm -f -- "$tmp"
    return 1
  fi
  if ! visudo -cf "$tmp" >/dev/null 2>&1; then
    log "WARNING: candidate ${file} failed visudo; leaving it unchanged"
    rm -f -- "$tmp"
    return 1
  fi
  cat "$tmp" >"$file"
  rm -f -- "$tmp"
  return 0
}

apply_sudoers_security() {
  local report="$1" backup file user
  command -v visudo >/dev/null 2>&1 || { log "WARNING: visudo missing; sudoers left unchanged"; return 0; }
  backup="${STATE_DIR}/sudoers.backup"
  cp -a /etc/sudoers "$backup"
  chmod 0600 "$backup"
  if strip_confirmed_sudoers_file /etc/sudoers; then
    chmod 0440 /etc/sudoers
    if visudo -c >/dev/null 2>&1; then
      log "Removed confirmed unauthorized full-privilege sudoers entries after visudo validation"
      printf 'SUDOERS_UPDATED\n' >>"$report"
    else
      cat "$backup" >/etc/sudoers
      chmod 0440 /etc/sudoers
      log "WARNING: restored sudoers after visudo rejected the applied file"
    fi
  fi
  for file in /etc/sudoers.d/*; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    cp -a "$file" "${STATE_DIR}/sudoers.d.$(basename "$file").backup"
    if strip_confirmed_sudoers_file "$file"; then
      printf 'SUDOERS_D_UPDATED %s\n' "$file" >>"$report"
      log "Removed confirmed unauthorized sudoers entries from ${file}"
    fi
    chown root:root "$file" 2>/dev/null || true
    chmod 0440 "$file" 2>/dev/null || true
  done
  visudo -c >/dev/null 2>&1 || log "WARNING: visudo still reports a sudoers problem"
  if ! grep -Eq '^[[:space:]]*%wheel[[:space:]]' /etc/sudoers && [[ -d /etc/sudoers.d ]]; then
    if ! grep -REq '^[[:space:]]*%wheel[[:space:]]' /etc/sudoers /etc/sudoers.d 2>/dev/null; then
      log "WARNING: %wheel sudo grant is absent; named administrator sudo was not invented"
    fi
  fi
  while IFS=: read -r user _; do
    if [[ "$user" != root ]] && sudoers_user_has_full_privilege "$user"; then
      if confirm_root_equivalent_account "$user"; then
        printf 'SUDO_FULL_CONFIRMED_REMAINING %s\n' "$user" >>"$report"
        log "WARNING: confirmed full sudo remains for ${user}"
      else
        printf 'SUDO_FULL_LEGITIMATE_OR_REVIEW %s\n' "$user" >>"$report"
        log "Preserved full sudo for unconfirmed administrator ${user}"
      fi
    fi
  done </etc/passwd
  return 0
}

authorized_key_line_valid() {
  local line="$1"
  [[ "$line" =~ ^[[:space:]]*# ]] && return 1
  [[ -z "${line// }" ]] && return 1
  printf '%s\n' "$line" | grep -Eq '(^|[[:space:]])(ssh-(rsa|dss|ed25519)|ecdsa-sha2-|sk-(ssh-ed25519|ecdsa-sha2-))'
}

authorized_keys_is_tampered() {
  local file="$1" line valid=0 content=0
  [[ -f "$file" && ! -L "$file" ]] || return 1
  grep -aEq 'localhost0\.xyz|Xorg\.X13|Kmod Manager|35ef4f8deae305c322cb9afc723d181ce778ec72a68' "$file" && return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ -z "${line// }" ]] && continue
    content=1
    authorized_key_line_valid "$line" && valid=1
  done <"$file"
  if [[ "$content" == 1 && "$valid" == 0 ]]; then
    return 0
  fi
  return 1
}

authorized_keys_keep_approved() {
  local file="$1" tmp line
  tmp="$(mktemp)"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if authorized_key_line_valid "$line"; then
      printf '%s\n' "$line" >>"$tmp"
    fi
  done <"$file"
  cat "$tmp"
  rm -f -- "$tmp"
}

quarantine_one_authorized_keys() {
  local report="$1" file="$2" owner group kept
  [[ -f "$file" ]] || return 0
  authorized_keys_is_tampered "$file" || return 0
  preserve_one_evidence "$file"
  owner="$(stat -c '%U' "$file" 2>/dev/null || echo root)"
  group="$(stat -c '%G' "$file" 2>/dev/null || echo root)"
  authorized_keys_keep_approved "$file" >"${STATE_DIR}/authorized_keys.kept"
  kept="$(grep -cve '^[[:space:]]*$' "${STATE_DIR}/authorized_keys.kept" 2>/dev/null || true)"
  [[ "$kept" =~ ^[0-9]+$ ]] || kept=0
  cat "${STATE_DIR}/authorized_keys.kept" >"$file"
  chown "${owner}:${group}" "$file" 2>/dev/null || true
  chmod 0600 "$file"
  rm -f -- "${STATE_DIR}/authorized_keys.kept"
  printf 'AUTHORIZED_KEYS_QUARANTINED %s kept=%s\n' "$file" "$kept" >>"$report"
  log "Quarantined tampered ${file}; preserved ${kept} approved key line(s)"
}

quarantine_tampered_authorized_keys() {
  local report="$1" file home
  quarantine_one_authorized_keys "$report" /root/.ssh/authorized_keys
  for home in /home/* /var/lib/asterisk; do
    [[ -d "$home" ]] || continue
    file="${home}/.ssh/authorized_keys"
    quarantine_one_authorized_keys "$report" "$file"
  done
  return 0
}

named_admin_with_sudo() {
  local user
  if getent group wheel >/dev/null 2>&1; then
    for user in $(getent group wheel | awk -F: '{print $4}' | tr ',' ' '); do
      [[ -n "$user" && "$user" != root ]] || continue
      getent passwd "$user" >/dev/null 2>&1 || continue
      echo "$user"
      return 0
    done
  fi
  while IFS=: read -r user _; do
    [[ "$user" != root ]] || continue
    sudoers_user_has_full_privilege "$user" || continue
    confirm_root_equivalent_account "$user" && continue
    echo "$user"
    return 0
  done </etc/passwd
  return 1
}

named_admin_has_approved_key() {
  local user="$1" home keys line
  home="$(getent passwd "$user" | awk -F: '{print $6}')"
  keys="${home}/.ssh/authorized_keys"
  [[ -f "$keys" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    authorized_key_line_valid "$line" && return 0
  done <"$keys"
  return 1
}

verify_named_administrator_access() {
  local report="$1" admin=""
  admin="$(named_admin_with_sudo || true)"
  if [[ -n "$admin" ]]; then
    printf 'NAMED_ADMIN %s\n' "$admin" >>"$report"
    log "Named administrator with sudo is present: ${admin}"
    if named_admin_has_approved_key "$admin"; then
      log "Named administrator ${admin} has an approved SSH key"
      printf 'NAMED_ADMIN_KEY_OK %s\n' "$admin" >>"$report"
    else
      log "WARNING: named administrator ${admin} has no approved SSH key yet"
    fi
  else
    printf 'NAMED_ADMIN_MISSING\n' >>"$report"
    log "WARNING: no named wheel/sudo administrator was found. Direct root SSH remains enabled until an approved alternative exists"
  fi
  if getent passwd root | grep -Eq '/bin/bash|/bin/sh'; then
    log "Emergency console access for root is preserved"
  fi
  return 0
}

ssh_hardening_approved() {
  [[ "${APPLY_SSH_HARDENING:-0}" == "1" || -f "${STATE_DIR}/ssh.hardening.approved" ]]
}

sshd_set_directive() {
  local cfg="$1" key="$2" value="$3"
  [[ -f "$cfg" ]] || return 0
  if grep -Eq "^[[:space:]]*${key}[[:space:]]" "$cfg"; then
    sed -i "s/^[[:space:]]*${key}.*/${key} ${value}/" "$cfg"
  else
    printf '\n%s %s\n' "$key" "$value" >>"$cfg"
  fi
}

restore_ssh_backups() {
  local cfg
  [[ -f "${STATE_DIR}/sshd_config.backup" ]] && cp -a "${STATE_DIR}/sshd_config.backup" /etc/ssh/sshd_config
  if [[ -d /etc/ssh/sshd_config.d && -d "${STATE_DIR}/sshd_config.d.backup" ]]; then
    for cfg in "${STATE_DIR}/sshd_config.d.backup"/*; do
      [[ -f "$cfg" ]] || continue
      cp -a "$cfg" "/etc/ssh/sshd_config.d/$(basename "$cfg")"
    done
  fi
}

apply_ssh_hardening_if_approved() {
  local report="$1" admin cfg
  [[ -f /etc/ssh/sshd_config ]] || return 0
  if ! ssh_hardening_approved; then
    log "SSH root/password login left unchanged. Approve with: touch ${STATE_DIR}/ssh.hardening.approved"
    printf 'SSH_HARDENING_SKIPPED\n' >>"$report"
    return 0
  fi
  admin="$(named_admin_with_sudo || true)"
  if [[ -z "$admin" ]] || ! named_admin_has_approved_key "$admin"; then
    log "WARNING: SSH hardening refused; named administrator key access is not verified"
    printf 'SSH_HARDENING_REFUSED\n' >>"$report"
    return 0
  fi
  cp -a /etc/ssh/sshd_config "${STATE_DIR}/sshd_config.backup"
  if [[ -d /etc/ssh/sshd_config.d ]]; then
    mkdir -p "${STATE_DIR}/sshd_config.d.backup"
    cp -a /etc/ssh/sshd_config.d/. "${STATE_DIR}/sshd_config.d.backup/" 2>/dev/null || true
  fi
  sshd_set_directive /etc/ssh/sshd_config PermitRootLogin no
  sshd_set_directive /etc/ssh/sshd_config PasswordAuthentication no
  for cfg in /etc/ssh/sshd_config.d/*; do
    [[ -f "$cfg" ]] || continue
    if grep -Eq '^[[:space:]]*(PermitRootLogin|PasswordAuthentication)' "$cfg"; then
      sshd_set_directive "$cfg" PermitRootLogin no
      sshd_set_directive "$cfg" PasswordAuthentication no
    fi
  done
  if sshd -t >/dev/null 2>&1; then
    systemctl reload sshd >/dev/null 2>&1 || systemctl reload ssh >/dev/null 2>&1 || true
    if systemctl is-active sshd >/dev/null 2>&1 || systemctl is-active ssh >/dev/null 2>&1; then
      log "SSH root login and password authentication disabled after verified named-admin access"
      printf 'SSH_HARDENING_APPLIED admin=%s\n' "$admin" >>"$report"
      return 0
    fi
  fi
  restore_ssh_backups
  systemctl reload sshd >/dev/null 2>&1 || systemctl reload ssh >/dev/null 2>&1 || true
  log "WARNING: restored sshd configuration after validation or reload failed"
  printf 'SSH_HARDENING_RESTORED\n' >>"$report"
  return 0
}

preserve_one_evidence() {
  local src="$1" dest
  dest="${QUARANTINE_ROOT}/evidence-live"
  install -d -m 0700 -o root -g root "$dest"
  [[ -e "$src" && ! -L "$src" ]] || return 0
  cp -a "$src" "$dest/$(echo "$src" | tr '/' '_')" 2>/dev/null || true
}

kmod_unit_confirmed() {
  local file="$1"
  [[ -f "$file" && ! -L "$file" ]] || return 1
  grep -aEq 'localhost0\.xyz|Xorg\.X13|curl.+\|[[:space:]]*bash' "$file"
}

quarantine_confirmed_file() {
  local file="$1" reason="$2" parent dir_immutable=0
  [[ -e "$file" && ! -L "$file" ]] || return 0
  preserve_one_evidence "$file"
  parent="$(dirname "$file")"
  if command -v chattr >/dev/null 2>&1; then
    lsattr -d "$parent" 2>/dev/null | grep -q 'i' && dir_immutable=1
    chattr -i "$parent" >/dev/null 2>&1 || true
    chattr -ia "$file" >/dev/null 2>&1 || true
  fi
  quarantine_persistence_file "$file"
  if [[ "$dir_immutable" == 1 ]]; then
    chattr +i "$parent" >/dev/null 2>&1 || true
  fi
  log "Quarantined confirmed ${reason}: ${file}"
}

file_looks_like_xmrig() {
  local file="$1"
  [[ -f "$file" && ! -L "$file" ]] || return 1
  grep -aEq 'xmrig|donate\.v2\.xmrig|XMRig' "$file" && return 0
  if command -v strings >/dev/null 2>&1; then
    strings "$file" 2>/dev/null | grep -Eq 'XMRig|donate\.v2\.xmrig.com' && return 0
  fi
  return 1
}

file_has_campaign_ioc() {
  local file="$1"
  [[ -f "$file" && ! -L "$file" ]] || return 1
  grep -aEq 'localhost0\.xyz|Xorg\.X13|kmod-manager|donate\.v2\.xmrig|164\.163\.210\.178|postroot\.sh' "$file"
}

scan_extended_persistence() {
  local report="$1" unit file lib pid cmd
  for unit in /etc/systemd/system/*.service /usr/lib/systemd/system/*.service /lib/systemd/system/*.service; do
    [[ -f "$unit" ]] || continue
    if kmod_unit_confirmed "$unit" || file_has_campaign_ioc "$unit"; then
      systemctl disable --now "$(basename "$unit")" >/dev/null 2>&1 || true
      quarantine_confirmed_file "$unit" "campaign systemd unit"
      systemctl daemon-reload >/dev/null 2>&1 || true
      printf 'SYSTEMD_CAMPAIGN %s\n' "$unit" >>"$report"
    fi
  done
  if [[ -f /etc/ld.so.preload ]]; then
    preserve_one_evidence /etc/ld.so.preload
    if grep -aEq 'kthreadd|libselinux\.so\.8' /etc/ld.so.preload; then
      while read -r lib; do
        [[ -n "$lib" && -e "$lib" ]] || continue
        quarantine_confirmed_file "$lib" "preload library"
      done < <(awk '{print $1}' /etc/ld.so.preload)
      quarantine_confirmed_file /etc/ld.so.preload "ld.so.preload"
      printf 'PRELOAD_QUARANTINED\n' >>"$report"
    else
      printf 'PRELOAD_REVIEW\n' >>"$report"
      log "WARNING: /etc/ld.so.preload present without confirmed campaign library; left in place"
    fi
  fi
  for file in /lib/kthreadd32.so /lib/kthreadd32.so.1 /lib64/kthreadd32.so /lib64/kthreadd32.so.1 \
              /usr/lib/kthreadd32.so /usr/lib/kthreadd32.c /usr/lib64/kthreadd32.so \
              /usr/sbin/kthreadd64 /sbin/kthreadd64 /usr/sbin/kthreadd32 /usr/bin/kthreadd64; do
    [[ -e "$file" ]] || continue
    if [[ "$file" == *.c ]] && grep -aEq 'kthreadd|constructor|dlsym' "$file"; then
      quarantine_confirmed_file "$file" "kthreadd source"
      printf 'KTHREAD_SOURCE %s\n' "$file" >>"$report"
    elif [[ "$file" == *.so* ]] && grep -aEq 'kthreadd|/etc/ld.so.preload|dlsym' "$file"; then
      quarantine_confirmed_file "$file" "kthreadd library"
      printf 'KTHREAD_LIB %s\n' "$file" >>"$report"
    elif file_looks_like_xmrig "$file"; then
      quarantine_confirmed_file "$file" "XMRig disguised as kthreadd"
      printf 'XMRIG %s\n' "$file" >>"$report"
    else
      printf 'KTHREAD_REVIEW %s\n' "$file" >>"$report"
      log "WARNING: ${file} left in place pending content confirmation"
    fi
  done
  while IFS= read -r -d '' file; do
    if file_looks_like_xmrig "$file"; then
      quarantine_confirmed_file "$file" "XMRig artifact"
      printf 'XMRIG %s\n' "$file" >>"$report"
    fi
  done < <(run_bounded 30 find /home /root /tmp /var/tmp /opt /etc/cron.d /var/spool/cron -xdev \( -iname '*xmrig*' -o -name 'config.json' \) -type f -print0 2>/dev/null)
  if command -v pgrep >/dev/null 2>&1; then
    while read -r pid; do
      [[ -n "$pid" ]] || continue
      cmd="$(tr '\0' ' ' <"/proc/${pid}/cmdline" 2>/dev/null || true)"
      if printf '%s' "$cmd" | grep -Eqi 'xmrig'; then
        preserve_one_evidence "/proc/${pid}/exe"
        kill "$pid" >/dev/null 2>&1 || true
        printf 'XMRIG_PROCESS %s\n' "$pid" >>"$report"
        log "Stopped confirmed XMRig process ${pid}"
      fi
    done < <(pgrep -f '[x]mrig' || true)
  fi
  for file in /etc/cron.d/* /var/spool/cron/* /etc/crontab; do
    [[ -f "$file" ]] || continue
    if file_has_campaign_ioc "$file" || file_looks_like_xmrig "$file"; then
      preserve_one_evidence "$file"
      grep -avE 'localhost0\.xyz|Xorg\.X13|kmod-manager|donate\.v2\.xmrig|164\.163\.210\.178|postroot\.sh|xmrig' "$file" >"${STATE_DIR}/cron.filtered" || true
      cat "${STATE_DIR}/cron.filtered" >"$file"
      printf 'CRON_CAMPAIGN_FILTERED %s\n' "$file" >>"$report"
      log "Removed confirmed campaign cron lines from ${file}"
    fi
  done
  if [[ -f /var/spool/cron/root ]] && grep -Eq '^[[:space:]]*0[[:space:]]+3[[:space:]]+\*[[:space:]]+\*[[:space:]]+\*[[:space:]]+/sbin/reboot' /var/spool/cron/root; then
    preserve_one_evidence /var/spool/cron/root
    grep -vE '^[[:space:]]*0[[:space:]]+3[[:space:]]+\*[[:space:]]+\*[[:space:]]+\*[[:space:]]+/sbin/reboot' /var/spool/cron/root >"${STATE_DIR}/cron.root.filtered" || true
    cat "${STATE_DIR}/cron.root.filtered" >/var/spool/cron/root
    chmod 0600 /var/spool/cron/root
    log "Removed unauthorized daily 03:00 reboot cron"
    printf 'REBOOT_CRON_REMOVED\n' >>"$report"
  fi
  for file in /etc/rc.local /etc/rc.d/rc.local /etc/rc.d/rc /etc/profile.d/*.sh; do
    [[ -f "$file" ]] || continue
    if grep -aEq 'swfix|/virt/swfix|localhost0\.xyz|Xorg\.X13|kmod-manager' "$file"; then
      preserve_one_evidence "$file"
      grep -avE 'swfix|/virt/swfix|localhost0\.xyz|Xorg\.X13|kmod-manager' "$file" >"${STATE_DIR}/rc.filtered"
      cat "${STATE_DIR}/rc.filtered" >"$file"
      log "Removed confirmed campaign startup reference from ${file}"
      printf 'STARTUP_CAMPAIGN_REMOVED %s\n' "$file" >>"$report"
    fi
  done
  return 0
}

pbx_runtime_writable_path() {
  local path="$1"
  case "$path" in
    /var/www/html/cache|/var/www/html/cache/*|\
    /var/www/html/templates_c|/var/www/html/templates_c/*|\
    /var/www/html/var|/var/www/html/var/*|\
    /var/www/html/tmp|/var/www/html/tmp/*|\
    /var/spool/asterisk|/var/spool/asterisk/*|\
    /var/lib/asterisk|/var/lib/asterisk/*|\
    /var/lib/asterisk/moh|/var/lib/asterisk/moh/*|\
    /var/lib/asterisk/sounds|/var/lib/asterisk/sounds/*|\
    /var/lib/automasapi|/var/lib/automasapi/*|\
    /var/www/html/recordings|/var/www/html/recordings/*|\
    /etc/asterisk|/etc/asterisk/*|\
    /tmp|/tmp/*|/var/tmp|/var/tmp/*)
      return 0
      ;;
  esac
  return 1
}

web_runtime_user() {
  printf '%s\n' "${WEB_USER:-asterisk}"
}

path_writable_by_web_runtime() {
  local path="$1" user group mode
  user="$(web_runtime_user)"
  [[ -e "$path" ]] || return 1
  mode="$(stat -c '%a' "$path" 2>/dev/null || true)"
  group="$(stat -c '%G' "$path" 2>/dev/null || true)"
  [[ "$(stat -c '%U' "$path" 2>/dev/null || true)" == "$user" ]] && return 0
  [[ "$mode" =~ [2367]$ ]] && return 0
  if [[ "$group" == "${WEB_GROUP:-asterisk}" || "$group" == "$user" ]] && [[ "$mode" =~ .[2367]. ]]; then
    return 0
  fi
  if command -v getfacl >/dev/null 2>&1; then
    getfacl -p "$path" 2>/dev/null | grep -Eq "^(user:${user}|group:${WEB_GROUP:-asterisk}|other):.*w" && return 0
  fi
  return 1
}

protect_code_directory() {
  local dir="$1" report="$2" user owner mode
  [[ -d "$dir" ]] || return 0
  pbx_runtime_writable_path "$dir" && return 0
  user="$(web_runtime_user)"
  owner="$(stat -c '%U:%G' "$dir" 2>/dev/null || true)"
  if [[ "$owner" == "${user}:"* || "$owner" == *":${user}" || "$owner" == *":${WEB_GROUP:-asterisk}" && "$(stat -c '%U' "$dir")" != root ]]; then
    chown root:"${WEB_GROUP:-asterisk}" "$dir" 2>/dev/null || true
    printf 'CODE_DIR_OWNER_RESTORED %s %s\n' "$dir" "$owner" >>"$report"
  fi
  mode="$(stat -c '%a' "$dir" 2>/dev/null || true)"
  if [[ "$mode" =~ .[2367]. ]]; then
    chmod g-w "$dir" 2>/dev/null || true
    printf 'CODE_DIR_GROUP_WRITE_REMOVED %s %s\n' "$dir" "$mode" >>"$report"
  fi
  if [[ "$mode" =~ [2367]$ ]]; then
    chmod o-w "$dir" 2>/dev/null || true
  fi
  if command -v setfacl >/dev/null 2>&1 && command -v getfacl >/dev/null 2>&1; then
    if getfacl -p "$dir" 2>/dev/null | grep -Eq "^(user:${user}|group:${WEB_GROUP:-asterisk}):.*w"; then
      setfacl -x "u:${user}" "$dir" >/dev/null 2>&1 || true
      setfacl -x "g:${WEB_GROUP:-asterisk}" "$dir" >/dev/null 2>&1 || true
      printf 'CODE_DIR_ACL_WRITE_REMOVED %s\n' "$dir" >>"$report"
    fi
  fi
}

protect_executable_file() {
  local file="$1" report="$2" user parent
  [[ -f "$file" && ! -L "$file" ]] || return 0
  pbx_runtime_writable_path "$file" && return 0
  user="$(web_runtime_user)"
  if [[ "$(stat -c '%U' "$file" 2>/dev/null || true)" == "$user" ]]; then
    chown root:"${WEB_GROUP:-asterisk}" "$file" 2>/dev/null || true
    printf 'EXEC_OWNER_RESTORED %s\n' "$file" >>"$report"
  fi
  if path_writable_by_web_runtime "$file"; then
    chmod go-w "$file" 2>/dev/null || true
    printf 'EXEC_WRITE_REMOVED %s\n' "$file" >>"$report"
  fi
  parent="$(dirname "$file")"
  protect_code_directory "$parent" "$report"
}

protect_code_tree() {
  local root="$1" report="${2:-/dev/null}" file dir
  [[ -d "$root" ]] || return 0
  security_progress "Checking executable-code protections under ${root}"
  protect_code_directory "$root" "$report"
  while IFS= read -r -d '' dir; do
    protect_code_directory "$dir" "$report"
  done < <(find "$root" -xdev -type d -print0 2>/dev/null)
  while IFS= read -r -d '' file; do
    protect_executable_file "$file" "$report"
  done < <(find "$root" -xdev -type f \( -name '*.php' -o -name '*.phtml' -o -name '*.phar' -o -name '*.sh' -o -perm -0100 \) -print0 2>/dev/null)
}

protect_critical_filesystem() {
  local report="$1" path owner mode
  if [[ -d /etc ]]; then
    owner="$(stat -c '%U:%G' /etc 2>/dev/null || true)"
    if [[ "$owner" != "root:root" ]]; then
      chown root:root /etc
      log "Restored /etc ownership to root:root"
      printf 'ETC_OWNER_RESTORED %s\n' "$owner" >>"$report"
    fi
  fi
  for path in / /root /etc /var/www/html /opt/automasapi /etc/systemd/system /etc/cron.d /etc/crontab /var/spool/cron; do
    [[ -e "$path" ]] || continue
    mode="$(stat -c '%a' "$path" 2>/dev/null || true)"
    if [[ "$mode" =~ [2367]$ ]]; then
      chmod o-w "$path" 2>/dev/null || true
      printf 'WORLD_WRITE_REMOVED %s %s\n' "$path" "$mode" >>"$report"
      log "Removed world-write from ${path}"
    fi
  done
  for path in /opt /var/www /usr/local/share/automasapi; do
    [[ -d "$path" ]] || continue
    protect_code_directory "$path" "$report"
  done
  protect_code_tree "$APP_ROOT" "$report"
  protect_code_tree "$PUBLIC_ROOT" "$report"
  if [[ -d /usr/local/share/automasapi ]]; then
    protect_code_tree /usr/local/share/automasapi "$report"
  fi
  if [[ -d /var/www/html ]]; then
    protect_code_directory /var/www/html "$report"
    if [[ -d /var/www/html/admin ]]; then
      protect_code_tree /var/www/html/admin "$report"
    fi
    find /var/www/html -xdev -maxdepth 2 -type f \( -name '*.php' -o -name '*.phtml' \) -print0 2>/dev/null \
      | while IFS= read -r -d '' file; do
          protect_executable_file "$file" "$report"
        done
  fi
  for path in /etc/systemd/system /etc/cron.d /etc/crontab /var/spool/cron /root; do
    [[ -e "$path" ]] || continue
    protect_code_directory "$path" "$report"
  done
  log "Executable code directories were checked for ownership, group write, ACLs and writable parents"
  log "Writable PBX directories for recordings, uploads, configuration and caching were left unchanged"
  return 0
}

mysql_audit_query() {
  local sql="$1" rootpw
  rootpw="$(issabel_value mysqlrootpwd)"
  [[ -n "$rootpw" && -n "${MYSQL_BIN:-}" ]] || return 0
  "$MYSQL_BIN" --protocol=socket -uroot -p"$rootpw" -N -e "$sql" 2>/dev/null || true
}

audit_database_users() {
  local report="$1" user host dbuser
  dbuser="$(read_config_value automasapi_db_user)"
  mysql_audit_query "SELECT user, host FROM mysql.user;" \
    | while read -r user host; do
        printf 'DB_USER %s@%s\n' "$user" "$host" >>"$report"
        if [[ "$user" == root && "$host" == "%" ]]; then
          log "WARNING: MariaDB root@% is present; removal requires approval and was not applied"
        fi
        if [[ -n "$dbuser" && "$user" == "$dbuser" && "$host" == "%" ]]; then
          log "WARNING: API database user ${dbuser}@% is not least-privilege host scoped"
        fi
      done
  mysql_audit_query "SELECT user, Super_priv, File_priv, Grant_priv FROM mysql.user WHERE user NOT IN ('root','mysql.sys','mysql.session','mysql.infoschema');" \
    | while read -r user super file grantp; do
        if [[ "$super" == Y || "$file" == Y || "$grantp" == Y ]]; then
          printf 'DB_PRIVILEGED %s super=%s file=%s grant=%s\n' "$user" "$super" "$file" "$grantp" >>"$report"
          log "WARNING: MariaDB user ${user} has elevated privileges"
        fi
      done
  return 0
}

audit_privilege_surfaces() {
  local report="$1" user uid shell grp
  while IFS=: read -r user _ uid _ _ _ shell; do
    printf 'LINUX_ACCOUNT %s uid=%s shell=%s\n' "$user" "$uid" "$shell" >>"$report"
  done </etc/passwd
  for grp in wheel sudo; do
    if getent group "$grp" >/dev/null 2>&1; then
      printf 'SUDO_GROUP %s\n' "$(getent group "$grp")" >>"$report"
    fi
  done
  mysql_audit_query "SELECT username FROM ampusers;" | while read -r user; do
    [[ -n "$user" ]] && printf 'ISSABEL_GUI_ACCOUNT %s\n' "$user" >>"$report"
  done
  if [[ -d /etc/freepbx.conf || -d /var/www/html/admin/modules/userman ]]; then
    printf 'FREEPBX_OR_USERMAN_PRESENT\n' >>"$report"
  fi
  awk 'BEGIN{IGNORECASE=1} $1 !~ /^;/ && $1=="[" {print "AMI_SECTION "$0}' /etc/asterisk/manager.conf 2>/dev/null >>"$report" || true
  awk 'BEGIN{IGNORECASE=1} $1 !~ /^;/ && $1=="[" {print "ARI_SECTION "$0}' /etc/asterisk/ari.conf 2>/dev/null >>"$report" || true
  if command -v asterisk >/dev/null 2>&1; then
    asterisk -rx 'sip show peers' 2>/dev/null | awk 'NR>1 && NF {print "SIP_PEER "$1}' | head -n 80 >>"$report" || true
    asterisk -rx 'pjsip show endpoints' 2>/dev/null | awk '/Endpoint:/ {print "PJSIP_ENDPOINT "$2}' | head -n 80 >>"$report" || true
  fi
  if [[ -f "${CONFIG_ROOT}/automasapi.conf" ]]; then
    printf 'API_DB_USER %s\n' "$(read_config_value automasapi_db_user)" >>"$report"
    printf 'API_AUTH_USER %s\n' "$(read_config_value automasapi_auth_user)" >>"$report"
  fi
  return 0
}

account_inventory_text() {
  {
    getent passwd
    echo '--GROUP--'
    getent group
    echo '--SUDO--'
    cat /etc/sudoers 2>/dev/null
    cat /etc/sudoers.d/* 2>/dev/null
  }
}

detect_account_privilege_changes() {
  local report="$1" current previous
  current="${STATE_DIR}/account-inventory.now"
  previous="${STATE_DIR}/account-inventory.baseline"
  account_inventory_text >"$current"
  chmod 0600 "$current"
  if [[ -f "$previous" ]] && ! cmp -s "$previous" "$current"; then
    printf 'ACCOUNT_OR_PRIVILEGE_CHANGE\n' >>"$report"
    log "WARNING: account, group or sudoers inventory changed since the last security snapshot"
    diff -u "$previous" "$current" >"${STATE_DIR}/account-inventory.diff" 2>/dev/null || true
    chmod 0600 "${STATE_DIR}/account-inventory.diff" 2>/dev/null || true
  fi
  cp -a "$current" "$previous"
  chmod 0600 "$previous"
  return 0
}

audit_network_exposure() {
  local report="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -lntup 2>/dev/null | awk 'NR==1 || /:22 |:80 |:443 |:3306 |:5038 |:5060 |:5061 |:8088 |:8089 /' >>"$report" || true
    ss -tn 2>/dev/null | awk '/:22 |:5038 |:3306 |:8089 / {print "PEER "$0}' | head -n 40 >>"$report" || true
  fi
  grep -nE 'bindaddr|permit|deny' /etc/asterisk/manager.conf 2>/dev/null | head -n 20 >>"$report" || true
  if grep -Eq '^[[:space:]]*permit[[:space:]]*=[[:space:]]*0\.0\.0\.0' /etc/asterisk/manager.conf 2>/dev/null; then
    log "WARNING: AMI permit includes 0.0.0.0; restriction requires approval and was not changed"
  fi
  if command -v ss >/dev/null 2>&1 && ss -lnt 2>/dev/null | grep -Eq '[:.]3306[[:space:]]'; then
    log "WARNING: MariaDB is listening; bind/user restriction requires approval and was not changed"
  fi
  if declare -F detect_firewall_backend >/dev/null 2>&1; then
    printf 'FIREWALL_BACKEND %s\n' "$(detect_firewall_backend)" >>"$report"
  fi
  return 0
}

monitor_sip_abuse() {
  local report="$1" count=0
  if [[ -f /var/log/asterisk/full ]]; then
    count="$(grep -c 'Registration from .* failed' /var/log/asterisk/full 2>/dev/null || true)"
    [[ "$count" =~ ^[0-9]+$ ]] || count=0
  fi
  printf 'SIP_REGISTER_FAILURES %s\n' "$count" >>"$report"
  if [[ "$count" =~ ^[0-9]+$ && "$count" -gt 50 ]]; then
    log "WARNING: elevated SIP registration failures detected (${count})"
  fi
  if command -v asterisk >/dev/null 2>&1; then
    asterisk -rx 'sip show peers' 2>/dev/null | awk 'tolower($0) ~ /unspecified|unknown/ {print}' | head -n 20 >>"$report" || true
  fi
  return 0
}

network_restrictions_approved() {
  [[ "${APPLY_NETWORK_RESTRICTIONS:-0}" == "1" || -f "${STATE_DIR}/network.restrictions.approved" ]]
}

service_ip_list_file() {
  local service="$1"
  case "$service" in
    ssh) printf '%s\n' "${STATE_DIR}/approved-ssh-ips" ;;
    ami) printf '%s\n' "${STATE_DIR}/approved-ami-ips" ;;
    mariadb) printf '%s\n' "${STATE_DIR}/approved-mariadb-ips" ;;
    *) return 1 ;;
  esac
}

collect_service_ips() {
  local service="$1" file
  printf '%s\n' 127.0.0.1 ::1
  if [[ "$service" == ssh ]]; then
    if [[ -n "${SSH_CLIENT:-}" ]]; then
      printf '%s\n' "${SSH_CLIENT%% *}"
    elif [[ -n "${SSH_CONNECTION:-}" ]]; then
      printf '%s\n' "${SSH_CONNECTION%% *}"
    fi
  fi
  file="$(service_ip_list_file "$service" || true)"
  if [[ -n "$file" && -s "$file" ]]; then
    grep -Ev '^[[:space:]]*(#|$)' "$file"
  elif [[ -s "${STATE_DIR}/approved-admin-ips" ]]; then
    # Legacy combined admin list. API trusted IPs are never added here.
    grep -Ev '^[[:space:]]*(#|$)' "${STATE_DIR}/approved-admin-ips"
  fi
}

service_ip_list_ready() {
  local service="$1" file
  file="$(service_ip_list_file "$service" || true)"
  if [[ -n "$file" && -f "$file" ]] && grep -Evq '^[[:space:]]*(#|$)' "$file"; then
    return 0
  fi
  if [[ -f "${STATE_DIR}/approved-admin-ips" ]] && grep -Evq '^[[:space:]]*(#|$)' "${STATE_DIR}/approved-admin-ips"; then
    return 0
  fi
  return 1
}

ensure_independent_ip_lists() {
  local service file
  mkdir -p "$STATE_DIR"
  for service in ssh ami mariadb; do
    file="$(service_ip_list_file "$service")"
    if [[ ! -f "$file" ]]; then
      {
        printf '# Independent %s administration allowlist.\n' "$service"
        printf '# API trusted IPs do not grant %s access.\n' "$service"
      } >"$file"
      chmod 0600 "$file"
    fi
  done
  return 0
}

valid_admin_ip_entry() {
  local value="$1"
  [[ "$value" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(/[0-9]+)?$ ]] && return 0
  [[ "$value" == *:* ]] && return 0
  return 1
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
      ;;
  esac
}

restrict_admin_port_firewalld() {
  local port="$1" service="$2" ip family
  firewall-cmd --permanent --remove-port="${port}/tcp" >/dev/null 2>&1 || true
  firewall-cmd --remove-port="${port}/tcp" >/dev/null 2>&1 || true
  if [[ "$port" == 22 ]]; then
    firewall-cmd --permanent --remove-service=ssh >/dev/null 2>&1 || true
    firewall-cmd --remove-service=ssh >/dev/null 2>&1 || true
  fi
  while IFS= read -r ip; do
    valid_admin_ip_entry "$ip" || continue
    family=ipv4
    [[ "$ip" == *:* ]] && family=ipv6
    firewall-cmd --permanent --add-rich-rule="rule family=${family} source address=${ip} port port=${port} protocol=tcp accept" >/dev/null 2>&1 || true
    firewall-cmd --add-rich-rule="rule family=${family} source address=${ip} port port=${port} protocol=tcp accept" >/dev/null 2>&1 || true
  done < <(collect_service_ips "$service" | awk 'NF && !seen[$0]++')
}

restrict_admin_port_iptables() {
  local port="$1" service="$2" ip
  while iptables -D INPUT -p tcp --dport "$port" -j ACCEPT >/dev/null 2>&1; do
    :
  done
  while IFS= read -r ip; do
    valid_admin_ip_entry "$ip" || continue
    [[ "$ip" == *:* ]] && continue
    iptables -C INPUT -p tcp -s "$ip" --dport "$port" -j ACCEPT >/dev/null 2>&1 \
      || iptables -I INPUT -p tcp -s "$ip" --dport "$port" -j ACCEPT
  done < <(collect_service_ips "$service" | awk 'NF && !seen[$0]++')
  iptables -C INPUT -p tcp --dport "$port" -j DROP >/dev/null 2>&1 \
    || iptables -A INPUT -p tcp --dport "$port" -j DROP
}

apply_network_restrictions_if_approved() {
  local report="$1" backend port service current_ssh
  ensure_independent_ip_lists
  if ! network_restrictions_approved; then
    log "AMI, MariaDB and SSH network restrictions were not applied. Approve only after independent trusted IPs are confirmed: touch ${STATE_DIR}/network.restrictions.approved"
    printf 'NETWORK_RESTRICTIONS_SKIPPED\n' >>"$report"
    return 0
  fi
  if ! service_ip_list_ready ssh || ! service_ip_list_ready ami || ! service_ip_list_ready mariadb; then
    log "WARNING: network restriction approval present but independent SSH, AMI or MariaDB IP lists are empty; no bind changes applied"
    printf 'NETWORK_RESTRICTIONS_REFUSED\n' >>"$report"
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
    return 0
  fi
  backup_firewall_state "$backend"
  while IFS='|' read -r port service; do
    case "$backend" in
      firewalld) restrict_admin_port_firewalld "$port" "$service" ;;
      iptables) restrict_admin_port_iptables "$port" "$service" ;;
      *)
        log "WARNING: network restriction backend ${backend} is not applied automatically"
        return 0
        ;;
    esac
  done <<'PORTS'
22|ssh
3306|mariadb
5038|ami
PORTS
  if [[ "$backend" == "firewalld" ]]; then
    firewall-cmd --reload >/dev/null 2>&1 || true
  fi
  if ! ss -lnt 2>/dev/null | grep -Eq '[:.]22[[:space:]]'; then
    restore_firewall_state "$backend"
    log "WARNING: restored firewall after SSH listener check failed"
    printf 'NETWORK_RESTRICTIONS_RESTORED\n' >>"$report"
    return 0
  fi
  if command -v apachectl >/dev/null 2>&1 && ! apachectl configtest >/dev/null 2>&1; then
    restore_firewall_state "$backend"
    log "WARNING: restored firewall after Apache health check failed"
    printf 'NETWORK_RESTRICTIONS_RESTORED\n' >>"$report"
    return 0
  fi
  log "Restricted SSH, MariaDB and AMI to their independent allowlists. API trusted IPs were not granted server administration access. SIP, RTP, WebRTC, HTTP and HTTPS remain open"
  printf 'NETWORK_RESTRICTIONS_APPLIED\n' >>"$report"
}

ensure_fail2ban_persistent() {
  command -v systemctl >/dev/null 2>&1 || return 0
  if [[ -d /etc/fail2ban ]]; then
    systemctl enable fail2ban >/dev/null 2>&1 || true
    if ! systemctl is-active fail2ban >/dev/null 2>&1; then
      systemctl start fail2ban >/dev/null 2>&1 || true
      log "Fail2ban was inactive and has been started"
    fi
    if command -v fail2ban-client >/dev/null 2>&1 && ! fail2ban-client ping >/dev/null 2>&1; then
      systemctl restart fail2ban >/dev/null 2>&1 || true
    fi
    systemctl is-enabled fail2ban >/dev/null 2>&1 && log "Fail2ban is enabled for reboot persistence" \
      || log "WARNING: Fail2ban is not enabled"
    if command -v fail2ban-client >/dev/null 2>&1; then
      fail2ban-client status >/dev/null 2>&1 || log "WARNING: Fail2ban health check failed"
    fi
  fi
  return 0
}

host_has_unverified_compromise() {
  awk -F: '$3==0 && $1!="root" && $7 !~ /(nologin|false)$/ {found=1} END{exit found?0:1}' /etc/passwd && return 0
  [[ -f /etc/ld.so.preload ]] && return 0
  [[ -f /etc/systemd/system/kmod-manager.service ]] && return 0
  authorized_keys_is_tampered /root/.ssh/authorized_keys && return 0
  [[ -f "${STATE_DIR}/webshell-scan.latest" ]] && grep -q '^confirmed=[1-9]' "${STATE_DIR}/webshell-scan.latest" && return 0
  return 1
}

host_has_compromise_history() {
  awk -F: '$3==0 && $1!="root" {found=1} END{exit found?0:1}' /etc/passwd && return 0
  host_has_unverified_compromise && return 0
  if [[ -f "${STATE_DIR}/webshell-scan.latest" ]] && grep -q '^confirmed=[1-9]' "${STATE_DIR}/webshell-scan.latest"; then
    return 0
  fi
  if [[ -f "${STATE_DIR}/host-audit.latest" ]] && grep -Eq 'UID0_CONFIRMED|ROOT_EQUIVALENT|WEBSHELL|PERSISTENCE_CONFIRMED' "${STATE_DIR}/host-audit.latest"; then
    return 0
  fi
  if [[ -d "${QUARANTINE_ROOT:-/var/lib/automasapi/quarantine}" ]]; then
    if find "${QUARANTINE_ROOT:-/var/lib/automasapi/quarantine}" -type f ! -path '*/evidence-*' ! -path '*/evidence-live/*' 2>/dev/null | grep -q .; then
      return 0
    fi
  fi
  return 1
}

record_compromise_history() {
  mkdir -p "$STATE_DIR"
  if [[ -f "${STATE_DIR}/host.previously_compromised" ]]; then
    chmod 0600 "${STATE_DIR}/host.previously_compromised"
    return 0
  fi
  if host_has_compromise_history; then
    printf 'previously-compromised %s\n' "$(date -Is)" >"${STATE_DIR}/host.previously_compromised"
  fi
  if [[ -f "${STATE_DIR}/host.previously_compromised" ]]; then
    chmod 0600 "${STATE_DIR}/host.previously_compromised"
  fi
  return 0
}

host_recovery_verified() {
  [[ -f "${STATE_DIR}/recovery.verified" ]]
}

trusted_baseline_allowed() {
  record_compromise_history
  if [[ -f "${STATE_DIR}/host.previously_compromised" ]] && ! host_recovery_verified; then
    return 1
  fi
  host_has_unverified_compromise && return 1
  return 0
}

write_host_integrity_snapshot() {
  local out="${STATE_DIR}/host-integrity.sha256" trusted="${STATE_DIR}/integrity.trusted"
  : >"$out"
  for path in /etc/passwd /etc/group /etc/sudoers /etc/ssh/sshd_config /root/.ssh/authorized_keys \
              /etc/asterisk/manager.conf /etc/asterisk/sip.conf /etc/asterisk/pjsip.conf \
              /etc/asterisk/ari.conf /etc/asterisk/http.conf \
              /var/www/html/admin/config.php /var/www/html/admin/views/footer.php \
              /etc/crontab /etc/ld.so.preload; do
    [[ -f "$path" && ! -L "$path" ]] || continue
    sha256sum "$path" >>"$out" 2>/dev/null || true
  done
  chmod 0600 "$out"
  if ! trusted_baseline_allowed; then
    rm -f "$trusted"
    printf 'unverified %s\n' "$(date -Is)" >"${STATE_DIR}/integrity.status"
    log "Integrity snapshot recorded as unverified; a previously compromised host is not trusted without verified clean recovery"
  else
    printf 'verified %s\n' "$(date -Is)" >"$trusted"
    printf 'verified %s\n' "$(date -Is)" >"${STATE_DIR}/integrity.status"
    log "Integrity snapshot recorded after no remaining confirmed host compromise indicators"
  fi
  chmod 0600 "${STATE_DIR}/integrity.status" "$trusted" 2>/dev/null || true
  return 0
}

compare_host_integrity_snapshot() {
  local baseline="${STATE_DIR}/host-integrity.sha256" current
  [[ -f "$baseline" ]] || return 0
  current="$(mktemp "${STATE_DIR}/host-integrity.now.XXXXXXXX")"
  : >"$current"
  awk '{print $2}' "$baseline" | while read -r path; do
    [[ -f "$path" ]] && sha256sum "$path" >>"$current" 2>/dev/null || true
  done
  if ! cmp -s "$baseline" "$current"; then
    log "WARNING: critical host file integrity changed; review ${LOG_ROOT}/incident-report.txt"
    diff -u "$baseline" "$current" >"${STATE_DIR}/host-integrity.diff" 2>/dev/null || true
    send_security_alert "Critical host file integrity changed on $(hostname 2>/dev/null || echo unknown)"
  fi
  rm -f -- "$current"
}

send_security_alert() {
  local message="$1" url
  url="$(read_config_value automasapi_security_alert_url)"
  [[ -n "$url" ]] || return 0
  command -v curl >/dev/null 2>&1 || return 0
  curl -k -sS --max-time 8 -H 'Content-Type: application/json' \
    -d "{\"source\":\"automasapi\",\"message\":$(printf '%s' "$message" | "${PHP_BIN:-php}" -r 'echo json_encode(stream_get_contents(STDIN));' 2>/dev/null || echo "\"alert\"")}" \
    "$url" >/dev/null 2>&1 || log "WARNING: external security alert delivery failed"
}

restore_issabel_gui_files() {
  local backup_dir="${STATE_DIR}/issabel-gui-backup"
  [[ -f "${backup_dir}/footer.php" ]] && cp -a "${backup_dir}/footer.php" /var/www/html/admin/views/footer.php
  [[ -f "${backup_dir}/config.php" ]] && cp -a "${backup_dir}/config.php" /var/www/html/admin/config.php
}

write_issabel_config_patcher() {
  local dest="$1"
  cat >"$dest" <<'PHP'
<?php
$cfg = $argv[1];
$footer = $argv[2];
$text = file_get_contents($cfg);
if ($text === false) {
    fwrite(STDERR, "read failed\n");
    exit(2);
}
if (strpos($text, 'Automas config.php server-side authorization') === false) {
    $auth = <<<'AUTH'

/* Automas config.php server-side authorization */
$automas_admin_auth = isset($_SESSION["AMP_user"]) && is_object($_SESSION["AMP_user"]);
if (!$automas_admin_auth && isset($_REQUEST["handler"])) {
	http_response_code(403);
	header("Content-Type: text/plain; charset=utf-8");
	echo "Authentication required";
	exit;
}
if (!$automas_admin_auth && isset($amp_conf) && is_array($amp_conf)) {
	$automas_keep = array(
		"AMPWEBROOT","VIEW_LOGIN","VIEW_OBE","VIEW_HEADER","VIEW_FOOTER","VIEW_MENU",
		"VIEW_NOACCESS","VIEW_BAD_REFFERER","VIEW_WELCOME","VIEW_WELCOME_NOMANAGER",
		"FOPWEBROOT","CHECKREFERER","AUTHTYPE","AMPEXTENSIONS","USE_PACKAGED_JS",
		"BRAND_ALT_JS","LANGUAGE","PHP_TIMEZONE","BRAND_FREEPBX_ALT_FOOT"
	);
	foreach (array_keys($amp_conf) as $automas_key) {
		if (in_array($automas_key, $automas_keep, true)) {
			continue;
		}
		if (preg_match("/PASS|SECRET|USER|HOST|DB|MANAGER|ARI|FOP|BIND|HTTP|KEY|TOKEN|AMP_ACCESS/i", $automas_key)) {
			unset($amp_conf[$automas_key]);
		}
	}
}
AUTH;
    $anchor = '/* If there is an action request then some sort of update is usually being done.';
    if (strpos($text, $anchor) === false) {
        $anchor = 'if (!isset($no_auth) && $action != \'\' && $amp_conf[\'CHECKREFERER\']) {';
    }
    if (strpos($text, $anchor) === false) {
        fwrite(STDERR, "bootstrap anchor missing\n");
        exit(2);
    }
    $text = preg_replace('/' . preg_quote($anchor, '/') . '/', $auth . "\n" . $anchor, $text, 1);
    $displayGate = <<<'GATE'

/* Automas unauthenticated display authorization */
if (!(isset($_SESSION["AMP_user"]) && is_object($_SESSION["AMP_user"])) && $display !== "badrefer") {
	$display = "noauth";
	$_REQUEST["display"] = "noauth";
}
GATE;
    if (strpos($text, 'ob_start();') === false) {
        fwrite(STDERR, "ob_start anchor missing\n");
        exit(2);
    }
    $text = preg_replace('/\nob_start\(\);/', $displayGate . "\nob_start();", $text, 1);
    if (file_put_contents($cfg, $text) === false) {
        exit(2);
    }
}
$footerText = file_get_contents($footer);
if ($footerText !== false && strpos($footerText, 'Automas unauthenticated PBX data redaction') === false) {
    $needle = 'if(!isset($covert)) $covert=false;';
    if (strpos($footerText, $needle) !== false) {
        $insert = $needle . "\n\$admin_auth = isset(\$_SESSION[\"AMP_user\"]) && is_object(\$_SESSION[\"AMP_user\"]);\nif (!\$admin_auth) {\n\t\$covert = true;\n\t\$extmap = json_encode(array());\n}\n";
        $footerText = preg_replace('/' . preg_quote($needle, '/') . '/', "/* Automas unauthenticated PBX data redaction */\n" . $insert, $footerText, 1);
        file_put_contents($footer, $footerText);
    }
}
exit(0);
PHP
}

protect_issabel_config_exposure() {
  local footer=/var/www/html/admin/views/footer.php
  local cfg=/var/www/html/admin/config.php
  local backup_dir body login_ok=0 patcher
  [[ -f "$footer" && -f "$cfg" ]] || { log "INFO  Issabel PBX GUI files not present; config.php protection skipped"; return 0; }
  backup_dir="${STATE_DIR}/issabel-gui-backup"
  mkdir -p "$backup_dir"
  if [[ ! -f "${backup_dir}/footer.php" ]] && ! grep -q 'Automas unauthenticated PBX data redaction' "$footer"; then
    cp -a "$footer" "${backup_dir}/footer.php"
  fi
  if [[ ! -f "${backup_dir}/config.php" ]] && ! grep -q 'Automas config.php server-side authorization' "$cfg"; then
    cp -a "$cfg" "${backup_dir}/config.php"
  fi
  patcher="$(mktemp "${STATE_DIR}/config-auth.XXXXXXXX.php")"
  write_issabel_config_patcher "$patcher"
  if ! "${PHP_BIN:-php}" "$patcher" "$cfg" "$footer"; then
    rm -f -- "$patcher"
    restore_issabel_gui_files
    log "WARNING: config.php authorization patch skipped"
    return 0
  fi
  rm -f -- "$patcher"
  chown root:"${WEB_GROUP:-asterisk}" "$cfg" "$footer" 2>/dev/null || true
  chmod 0644 "$cfg" "$footer" 2>/dev/null || true
  chmod go-w "$cfg" "$footer" 2>/dev/null || true
  if ! php_file_ok "$footer" || ! php_file_ok "$cfg"; then
    restore_issabel_gui_files
    log "WARNING: restored Issabel GUI files after PHP syntax check failed"
    return 0
  fi
  body="$(mktemp)"
  if command -v curl >/dev/null 2>&1; then
    curl -k -sS --max-time 12 https://127.0.0.1/admin/config.php -o "$body" || \
      curl -k -sS --max-time 12 http://127.0.0.1/admin/config.php -o "$body" || true
    grep -qiE 'password|login|username' "$body" && login_ok=1
    if grep -Eq 'HTTPBINDADDRESS|AMP_ACCESS_DB_CREDS|AMPDBPASS|AMPMGRPASS|User Extension' "$body"; then
      restore_issabel_gui_files
      log "WARNING: restored Issabel config.php after unauthenticated leak check failed"
      rm -f -- "$body"
      return 0
    fi
    if [[ "$login_ok" != 1 ]]; then
      restore_issabel_gui_files
      log "WARNING: restored Issabel config.php after login page check failed"
      rm -f -- "$body"
      return 0
    fi
    curl -k -sS --max-time 12 "https://127.0.0.1/admin/config.php?handler=api" -o "$body" || \
      curl -k -sS --max-time 12 "http://127.0.0.1/admin/config.php?handler=api" -o "$body" || true
    if grep -Eq 'HTTPBINDADDRESS|AMPDBPASS|AMPMGRPASS' "$body" \
       || ! grep -qiE 'Authentication required|login|username|password' "$body"; then
      restore_issabel_gui_files
      log "WARNING: restored Issabel config.php after unauthenticated handler check failed"
      rm -f -- "$body"
      return 0
    fi
  fi
  rm -f -- "$body"
  log "Unauthenticated /admin/config.php access now requires server-side Issabel authentication"
  return 0
}

verify_admin_and_pbx_health() {
  local report="$1"
  if [[ "$(id -u)" -eq 0 ]]; then
    printf 'ROOT_SESSION_OK\n' >>"$report"
  fi
  if command -v visudo >/dev/null 2>&1 && visudo -c >/dev/null 2>&1; then
    printf 'SUDOERS_VALID\n' >>"$report"
  else
    log "WARNING: sudoers validation failed during completion check"
  fi
  if command -v sshd >/dev/null 2>&1 && sshd -t >/dev/null 2>&1; then
    printf 'SSHD_CONFIG_OK\n' >>"$report"
  fi
  if pgrep -x asterisk >/dev/null 2>&1 || pidof asterisk >/dev/null 2>&1; then
    printf 'ASTERISK_RUNNING\n' >>"$report"
  else
    log "WARNING: Asterisk is not running during security completion check"
  fi
  if command -v apachectl >/dev/null 2>&1 && apachectl configtest >/dev/null 2>&1; then
    printf 'APACHE_CONFIG_OK\n' >>"$report"
  fi
  return 0
}

detect_security_recurrence() {
  local report="$1"
  record_compromise_history
  ensure_independent_ip_lists
  security_progress "Hourly monitor: account inventory"
  detect_account_privilege_changes "$report"
  security_progress "Hourly monitor: account privileges"
  apply_account_privilege_security "$report"
  security_progress "Hourly monitor: sudoers"
  apply_sudoers_security "$report"
  security_progress "Hourly monitor: SSH keys"
  quarantine_tampered_authorized_keys "$report"
  security_progress "Hourly monitor: persistence"
  scan_extended_persistence "$report"
  security_progress "Hourly monitor: executable-code protection"
  protect_critical_filesystem "$report"
  protect_issabel_config_exposure
  ensure_fail2ban_persistent
  write_host_integrity_snapshot
  compare_host_integrity_snapshot
  monitor_sip_abuse "$report"
  if ! trusted_baseline_allowed; then
    rm -f "${STATE_DIR}/integrity.trusted"
  fi
  if host_has_unverified_compromise; then
    send_security_alert "Security recurrence indicators remain on $(hostname 2>/dev/null || echo unknown)"
  fi
  return 0
}

apply_privilege_security_phase() {
  local report="${STATE_DIR}/host-audit.latest"
  mkdir -p "$STATE_DIR" "$LOG_ROOT" "$QUARANTINE_ROOT"
  [[ -f "$report" ]] || : >"$report"
  chmod 0600 "$report"
  record_compromise_history
  ensure_independent_ip_lists
  security_progress "Auditing privilege surfaces"
  audit_privilege_surfaces "$report"
  security_progress "Comparing account inventory"
  detect_account_privilege_changes "$report"
  security_progress "Applying account privilege controls"
  apply_account_privilege_security "$report"
  security_progress "Reviewing sudoers"
  apply_sudoers_security "$report"
  security_progress "Checking SSH authorized_keys"
  quarantine_tampered_authorized_keys "$report"
  verify_named_administrator_access "$report"
  apply_ssh_hardening_if_approved "$report"
  security_progress "Scanning persistence artifacts"
  scan_extended_persistence "$report"
  security_progress "Protecting executable code paths"
  protect_critical_filesystem "$report"
  security_progress "Auditing database users and network exposure"
  audit_database_users "$report"
  audit_network_exposure "$report"
  monitor_sip_abuse "$report"
  apply_network_restrictions_if_approved "$report"
  ensure_fail2ban_persistent
  protect_issabel_config_exposure
  write_host_integrity_snapshot
  verify_admin_and_pbx_health "$report"
  send_security_alert "Automas host security phase completed on $(hostname 2>/dev/null || echo unknown)"
  log "Host privilege, persistence, SSH, filesystem and monitoring phase completed"
  log "WARNING: live containment is not a clean rebuild of a previously compromised server"
  return 0
}
