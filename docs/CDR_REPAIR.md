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
GRANT SELECT ON information_schema.* TO 'automasapi_maint'@'localhost';
```

The normal API database user must not receive `ALTER`. Manual grant steps are only needed if `AUTOMASAPI_SKIP_CDR_MAINT=1` was set.
