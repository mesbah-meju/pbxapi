# Automas API — CDR retrieval and database repair

Ordinary `/cdr/records`, `/cdr/latest`, `/cdr/bounds`, and `/cdr/schema` never alter schema.

## CDR read endpoints

| Method | Path | Purpose |
|--------|------|---------|
| `GET` | `/pbxapi/cdr/records` | Keyset page (`after_id`, `limit`, optional `until_id`, `fields`, `collapse`, `aggregate`) |
| `GET` | `/pbxapi/cdr/latest` | Newest primary-key cursor |
| `GET` | `/pbxapi/cdr/bounds` | Retention-window start cursor for `from_date` |
| `GET` | `/pbxapi/cdr/schema` | Contract version, capabilities, projections |

Existing `/automasapi` installs keep that public path on update.

`GET /cdr/schema` advertises contract version 4 and, when the table supports them:

- `keyset_pagination`
- `until_id_bound`
- `latest_cursor`
- `date_bounds`
- `reporting_projection`
- `scan_accounting`
- `ring_attempt_collapse`
- `logical_session_aggregation`

`aggregate=logical_sessions` collapses incoming sessions by `linkedid` and preserves genuine outgoing attempts by `uniqueid`. Incoming records include `logical_call_evidence` with per-extension agent evidence. Pages never split a logical session; `next_cursor` is the last scanned raw id of a closed range.

Default `/cdr/records` without `aggregate` or `collapse` remains a raw keyset page so existing clients keep working. Extra scan-accounting fields are additive.

## Repair endpoints

| Method | Path | Purpose |
|--------|------|---------|
| `GET` | `/automasapi/cdr/db-repair/status` | Assess primary-key and aggregation-index readiness |
| `POST` | `/automasapi/cdr/db-repair` | Perform additive repair after explicit approval |

## Authorization

- Valid JWT (Issabel AMI credential login remains compatible)
- Trusted IP allowlist (when configured)
- `admin` permission in the JWT
- Host-side enablement: `automasapi_cdr_repair=enabled` in `/etc/automasapi/automasapi.conf`
- Maintenance credentials: `automasapi_cdr_maint_db_user` / `automasapi_cdr_maint_db_pass`
- Server approval secret: `automasapi_cdr_repair_approval_token` (host prerequisite only; never treated as client approval)
- POST confirmation, either:
  - Go CDR service / form contract: `confirm=apply-cdr-schema-repair` (or the narrower `add-cdr-primary-key` / `create-cdr-aggregation-indexes` tokens when only that change is required)
  - Automas JSON contract: `confirm_backup_completed`, `confirm_maintenance_window`, and `approval_token`
- If a request includes `approval_token`, it must match the configured secret
- ALTER runs only via the maintenance database account

`install.sh` and `update.sh` create the dedicated maintenance account, apply the table-level grants, and write a unique approval secret when those values are missing or still placeholders. Existing credentials are preserved. First-time provisioning enables repair so the Go workflow can proceed without manual database setup on each PBX. Later updates keep an operator-set `automasapi_cdr_repair=disabled`. Repair remains unavailable when the enable flag is absent or not `enabled`. Confirmed repair still requires an authenticated administrator.

## Compatibility rules

Compatible (no repair): single-column numeric primary key (`tinyint`…`bigint`, optional unsigned) plus the required aggregation indexes.

Required indexes (created only when no existing index already starts with the same columns):

- `idx_cdr_linkedid` (`linkedid`)
- `idx_cdr_uniqueid` (`uniqueid`)
- `idx_cdr_calldate` (`calldate`)
- `idx_cdr_id_cursor` (`id`)

Manual review (no automatic ALTER):

- Existing primary key that is not numeric / not single-column
- `id` column present without a compatible primary key

Repairable:

- No primary key and no `id` column  
  → `ALTER TABLE cdr ADD COLUMN id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY FIRST`  
  → existing rows preserved
- Missing aggregation indexes on InnoDB  
  → online `ADD INDEX` with `ALGORITHM=INPLACE, LOCK=NONE`

Idempotent: a ready schema returns success. Concurrent repairs are blocked by a lock file.

## Maintenance grants

The installer applies these grants automatically:

```sql
GRANT SELECT, ALTER ON asteriskcdrdb.cdr TO 'automasapi_maint'@'localhost';
```

The normal API database user must not receive `ALTER`. Manual grant steps are only needed if `AUTOMASAPI_SKIP_CDR_MAINT=1` was set.

## Direct PBX CDR reports

These read-only endpoints compute call reports directly from the PBX `cdr` table. They run alongside the Go CDR `/cdr/*` endpoints and do not change those endpoints, their contract version, or their response format.

| Method | Path | Purpose | Permission |
|--------|------|---------|------------|
| `GET` | `/pbxapi/callsummary` | Totals, status/direction breakdown, daily, hourly and per-extension figures | `read` |
| `GET` | `/pbxapi/calllogs` | Paginated logical call list (`page`, `per_page` ≤ 100) | `read` |
| `GET` | `/pbxapi/callrecording` | Stream or download (`download=1`) a call recording, with HTTP Range | `read` + `recordings` |
| `GET` | `/pbxapi/calllivestatus` | Live extension state through the existing Issabel AMI account | `read` + `ami` |

`admin` implies every permission, so tokens issued with the default permission list keep working.

Shared summary/logs parameters: `extensions` (required, comma-separated digits, at most 200), `from` and `to` (`YYYY-MM-DD`), `direction` (`inbound`/`outbound`), `status` (`ANSWERED`, `NO ANSWER`, `BUSY`, `FAILED`, `CONGESTION`), and `search` or `number` (at most 64 characters).

Load limits:

- The date range is always bounded. Omitted dates default to the last `automasapi_cdr_report_max_days` days (default 92, maximum 366). Larger ranges return `422`.
- Reports use their own account, capped at `automasapi_cdr_report_max_connections` concurrent connections (default 4). Excess requests return `429` with `Retry-After`.
- Each statement is limited to 55 seconds where MariaDB/MySQL supports it. Temporary tables are per connection and dropped after each request.
- Recording lookups are bounded to the `calldate` window encoded in the Asterisk `linkedid`, and never scan the recording directory tree.

Recording access: the requested `extension` must be a party to the call, the file must resolve inside `automasapi_cdr_recording_dir`, only `wav`, `gsm`, `mp3` and `ogg` files are served, and each access is written to `security.log` as `recording_access`. Telephony WAV and GSM recordings are converted to PCM WAV for browser playback and cached for one hour in a private temporary directory.

Errors return `{"success": false, "message": "...", "error": {"code": "...", "message": "..."}}`. Database error details are logged on the server and never returned to clients.

### Report grants

The installer applies these grants automatically:

```sql
GRANT SELECT ON asteriskcdrdb.cdr TO 'automasapi_report'@'localhost';
GRANT CREATE TEMPORARY TABLES ON asteriskcdrdb.* TO 'automasapi_report'@'localhost';
ALTER USER 'automasapi_report'@'localhost' WITH MAX_USER_CONNECTIONS 4;
```

The report account cannot modify real tables. Manual grant steps are only needed if `AUTOMASAPI_SKIP_CDR_REPORT=1` was set; then also set `automasapi_cdr_report_db_user` and `automasapi_cdr_report_db_pass`. Without those values the report endpoints return `503 cdr_report_unavailable` and never fall back to MySQL root.
