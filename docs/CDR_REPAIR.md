# Automas API — CDR Database Repair

Authenticated admin-only JSON endpoints. Ordinary `/cdr/records`, `/cdr/latest`, and `/cdr/schema` never alter schema.

## Endpoints

| Method | Path | Purpose |
|--------|------|---------|
| `GET` | `/automasapi/cdr/db-repair/status` | Assess primary-key compatibility / repairability |
| `POST` | `/automasapi/cdr/db-repair` | Perform additive repair after explicit approval |

## Authorization

- Valid JWT (Issabel AMI credential login remains compatible)
- Trusted IP allowlist (when configured)
- `admin` permission in the JWT
- POST additionally requires:
  - `confirm_backup_completed: true`
  - `confirm_maintenance_window: true`
  - `approval_token` matching `automasapi_cdr_repair_approval_token`
- ALTER runs only via `automasapi_cdr_maint_db_user` / `automasapi_cdr_maint_db_pass`

## Compatibility rules

Compatible (no repair): single-column numeric primary key (`tinyint`…`bigint`, optional unsigned) — same rule as CDR cursor sync.

Manual review (no automatic ALTER):

- Existing primary key that is not numeric / not single-column
- `id` column present without a compatible primary key

Repairable:

- No primary key and no `id` column  
  → `ALTER TABLE cdr ADD COLUMN id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY FIRST`  
  → existing rows preserved

Idempotent: compatible schema returns success with `changed: false`. Concurrent repairs are blocked by a lock file.
