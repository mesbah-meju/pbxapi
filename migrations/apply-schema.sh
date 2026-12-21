#!/usr/bin/env bash
# Installer-managed schema preparation. Never run from API requests.
# Adds missing compatible primary keys and indexes only. Does not rewrite incompatible schemas.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# When installed, this file lives under /usr/local/share/automasapi/migrations or the package tree.
if [[ -f "${ROOT}/install-lib.sh" ]]; then
  # shellcheck disable=SC1091
  source "${ROOT}/install-lib.sh"
elif [[ -f /usr/local/share/automasapi/install-lib.sh ]]; then
  # shellcheck disable=SC1091
  source /usr/local/share/automasapi/install-lib.sh
else
  echo "ERROR: install-lib.sh not found" >&2
  exit 1
fi

die() { echo "ERROR: $*" >&2; exit 1; }
log() { echo "$*"; }

detect_runtime
MYSQL_BIN="${MYSQL_BIN:-mysql}"
[[ -n "$MYSQL_BIN" ]] || die "mysql client missing"

rootpw="$(issabel_value mysqlrootpwd)"
[[ -n "$rootpw" ]] || die "mysqlrootpwd missing"
db_name="$(read_config_value automasapi_db_name)"
cdr_db="$(read_config_value automasapi_cdr_db_name)"
[[ -n "$db_name" ]] || db_name="asterisk"
[[ -n "$cdr_db" ]] || cdr_db="asteriskcdrdb"

table_exists() {
  local db="$1" table="$2"
  local n
  n="$(mysql_root_query "$rootpw" "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='$(sql_escape "$db")' AND TABLE_NAME='$(sql_escape "$table")'")"
  [[ "$(printf '%s' "$n" | tr -d '[:space:]')" == "1" ]]
}

primary_key_columns() {
  local db="$1" table="$2"
  mysql_root_query "$rootpw" "SELECT COLUMN_NAME FROM information_schema.STATISTICS WHERE TABLE_SCHEMA='$(sql_escape "$db")' AND TABLE_NAME='$(sql_escape "$table")' AND INDEX_NAME='PRIMARY' ORDER BY SEQ_IN_INDEX" | tr '\n' ',' | sed 's/,$//'
}

column_exists() {
  local db="$1" table="$2" column="$3"
  local n
  n="$(mysql_root_query "$rootpw" "SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$(sql_escape "$db")' AND TABLE_NAME='$(sql_escape "$table")' AND COLUMN_NAME='$(sql_escape "$column")'")"
  [[ "$(printf '%s' "$n" | tr -d '[:space:]')" == "1" ]]
}

index_covers() {
  local db="$1" table="$2"
  shift 2
  local wanted=("$@")
  local indexes
  indexes="$(mysql_root_query "$rootpw" "SELECT INDEX_NAME FROM information_schema.STATISTICS WHERE TABLE_SCHEMA='$(sql_escape "$db")' AND TABLE_NAME='$(sql_escape "$table")' GROUP BY INDEX_NAME")"
  local idx cols
  while IFS= read -r idx; do
    [[ -n "$idx" ]] || continue
    cols="$(mysql_root_query "$rootpw" "SELECT COLUMN_NAME FROM information_schema.STATISTICS WHERE TABLE_SCHEMA='$(sql_escape "$db")' AND TABLE_NAME='$(sql_escape "$table")' AND INDEX_NAME='$(sql_escape "$idx")' ORDER BY SEQ_IN_INDEX")"
    local col_arr=()
    local c
    while IFS= read -r c; do
      [[ -n "$c" ]] && col_arr+=("$c")
    done <<<"$cols"
    [[ "${#col_arr[@]}" -ge "${#wanted[@]}" ]] || continue
    local match=1 i
    for i in "${!wanted[@]}"; do
      if [[ "${col_arr[$i],,}" != "${wanted[$i],,}" ]]; then
        match=0
        break
      fi
    done
    [[ "$match" -eq 1 ]] && return 0
  done <<<"$indexes"
  return 1
}

prepare_pk() {
  local db="$1" table="$2" expected="$3" sql="$4"
  table_exists "$db" "$table" || { log "SKIP  ${db}.${table} (table absent)"; return 0; }
  local pk
  pk="$(primary_key_columns "$db" "$table")"
  if [[ -z "$pk" ]]; then
    mysql_root_sql "$rootpw" "USE \`${db}\`; ${sql}" || die "Failed to add primary key on ${db}.${table}"
    log "APPLY ${db}.${table} primary key"
    return 0
  fi
  if [[ "${pk,,}" == "${expected,,}" ]]; then
    log "OK    ${db}.${table} primary key"
    return 0
  fi
  log "SKIP  ${db}.${table} incompatible primary key (${pk})"
}

prepare_index() {
  local db="$1" table="$2" name="$3"
  shift 3
  local cols=("$@")
  table_exists "$db" "$table" || return 0
  local col
  for col in "${cols[@]}"; do
    column_exists "$db" "$table" "$col" || { log "SKIP  ${db}.${table} ${name} (missing column ${col})"; return 0; }
  done
  if index_covers "$db" "$table" "${cols[@]}"; then
    log "OK    ${db}.${table} index covering ${cols[*]}"
    return 0
  fi
  local quoted=()
  for col in "${cols[@]}"; do
    quoted+=("\`${col}\`")
  done
  local collist
  collist="$(IFS=,; echo "${quoted[*]}")"
  mysql_root_sql "$rootpw" "ALTER TABLE \`${db}\`.\`${table}\` ADD INDEX \`${name}\` (${collist})" \
    || die "Failed to add index ${name} on ${db}.${table}"
  log "APPLY ${db}.${table} index ${name}"
}

log "Preparing installer-managed schema"

prepare_pk "$db_name" "incoming" "extension,cidnum" "ALTER TABLE \`incoming\` ADD PRIMARY KEY (\`extension\`,\`cidnum\`)"
prepare_pk "$db_name" "meetme" "exten" "ALTER TABLE \`meetme\` ADD PRIMARY KEY (\`exten\`)"

if table_exists "$db_name" "bosssecretary_group"; then
  pk="$(primary_key_columns "$db_name" "bosssecretary_group")"
  extra="$(mysql_root_query "$rootpw" "SELECT EXTRA FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$(sql_escape "$db_name")' AND TABLE_NAME='bosssecretary_group' AND COLUMN_NAME='id_group'")"
  if [[ "${pk,,}" == "id_group" && "$extra" == *auto_increment* ]]; then
    log "OK    ${db_name}.bosssecretary_group primary key"
  elif [[ -z "$pk" ]] && column_exists "$db_name" "bosssecretary_group" "id_group"; then
    mysql_root_sql "$rootpw" "ALTER TABLE \`${db_name}\`.\`bosssecretary_group\` MODIFY \`id_group\` int(10) NOT NULL AUTO_INCREMENT, ADD PRIMARY KEY (\`id_group\`)" \
      || die "Failed to prepare bosssecretary_group primary key"
    log "APPLY ${db_name}.bosssecretary_group primary key"
  else
    log "SKIP  ${db_name}.bosssecretary_group incompatible schema (${pk:-no-pk})"
  fi
fi

if table_exists "$cdr_db" "cdr"; then
  pk="$(primary_key_columns "$cdr_db" "cdr")"
  if [[ -z "$pk" ]]; then
    if column_exists "$cdr_db" "cdr" "id"; then
      log "SKIP  ${cdr_db}.cdr id exists without a compatible primary key"
    else
      mysql_root_sql "$rootpw" "ALTER TABLE \`${cdr_db}\`.\`cdr\` ADD COLUMN \`id\` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY FIRST" \
        || die "Failed to add CDR primary key"
      log "APPLY ${cdr_db}.cdr primary key"
    fi
  elif [[ "$pk" == *","* ]]; then
    log "SKIP  ${cdr_db}.cdr incompatible primary key (${pk})"
  else
    log "OK    ${cdr_db}.cdr primary key (${pk})"
  fi
  prepare_index "$cdr_db" "cdr" "idx_cdr_linkedid" "linkedid"
  prepare_index "$cdr_db" "cdr" "idx_cdr_uniqueid" "uniqueid"
  prepare_index "$cdr_db" "cdr" "idx_cdr_calldate" "calldate"
  if column_exists "$cdr_db" "cdr" "id"; then
    prepare_index "$cdr_db" "cdr" "idx_cdr_id_cursor" "id"
  fi
fi

# Helpful lookup indexes used by existing controllers. Created only when absent.
prepare_index "$db_name" "sip" "idx_sip_id" "id"
prepare_index "$db_name" "trunks" "idx_trunks_channelid" "channelid"
prepare_index "$db_name" "incoming" "idx_incoming_extension" "extension"
prepare_index "$db_name" "queues_details" "idx_queues_details_id" "id"
prepare_index "$db_name" "outbound_route_trunks" "idx_ort_route" "route_id"

log "Schema preparation complete"
