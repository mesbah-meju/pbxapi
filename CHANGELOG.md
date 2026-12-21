# Automas API changelog

## 1.0.0-rc.3 — 2026-12-21

Staging release for Issabel 5.

- Installer now defaults the public URL to `/pbxapi`, with an optional fresh-install name.
- Updates preserve the existing public URL, credentials and configuration.
- Package integrity is verified before server files are modified.
- Database, JWT and maintenance secrets are generated when placeholders remain.
- Request-time schema changes moved to installer-managed migrations.
- Fresh install and update activate the public API automatically.
- Refresh tokens are rejected as API access credentials.
- Apache, Fail2ban, log rotation, runtime permissions, and additive firewall allows are installer-managed.
- `automasapi-ctl` can manage trusted IPs, HTTPS, security status, and firewall status after installation.
- API IP restrictions stay separate from SIP, RTP, AMI, WebRTC, and SSH firewall rules.
- The public API is activated only after deployment and health checks succeed.
- Release packaging keeps LF line endings, includes the Fail2ban filter, and generates checksums from the Linux archive files.
- Live `config/automasapi.conf` credentials remain excluded from the package.

## 1.0.0-rc.2 — 2026-12-21

Staging release for Issabel 5. Fresh install, update, and rollback paths are unchanged.

### CDR retrieval

- CDR contract version 4 with `GET /cdr/schema`, `GET /cdr/latest`, `GET /cdr/bounds`, and keyset `GET /cdr/records`.
- Optional `until_id`, field projection, `collapse=ring_attempts`, and `aggregate=logical_sessions`.
- Incoming logical sessions collapse by `linkedid`; outgoing attempts remain distinct by `uniqueid`.
- Incoming records include `logical_call_evidence` for per-extension agent evidence.
- Pages do not split a logical session; scan-accounting fields remain additive for existing raw-page clients.
- CDR reads, bounds, aggregation, and repair inspection use a dedicated timeout (`automasapi_cdr_db_timeout`, default 60 seconds).

### CDR schema repair

- Authenticated admin repair inspects and repairs a missing numeric primary key and the aggregation indexes `idx_cdr_linkedid`, `idx_cdr_uniqueid`, `idx_cdr_calldate`, and `idx_cdr_id_cursor`.
- `GET /cdr/db-repair/status` and `POST /cdr/db-repair` stay JWT-authenticated and admin-only.
- Go CDR compatibility: `POST` with `confirm=apply-cdr-schema-repair` (or the narrower confirmation tokens when only that change is required).
- Automas JSON clients may still send `confirm_backup_completed`, `confirm_maintenance_window`, and `approval_token`.
- A configured server approval secret is a host prerequisite only. It is never treated as client approval.
- ALTER runs only through the dedicated maintenance database account. The normal API database user does not receive `ALTER`.

### Maintenance provisioning

- Fresh install and update provision the dedicated CDR maintenance account, table-level grants, and a unique approval secret when those values are missing or still placeholders.
- Existing credentials, JWT, IP allowlists, AMI settings, and API database grants are preserved.
- First-time provisioning enables repair so each PBX does not need manual maintenance-database setup. Later updates keep an operator-set `automasapi_cdr_repair=disabled`.
- Confirmed repair still requires an authenticated administrator.

### Compatibility

- Public base path remains `/automasapi`.
- `install.sh`, `update.sh`, `upgrade.sh`, and `rollback.sh` keep the existing deployment roots, activation gate, config preservation, and explicit rollback confirmation.
- Updates still skip API database grant changes unless explicitly requested. CDR maintenance provisioning runs separately and does not rotate existing secrets.

## 1.0.0-rc.1

Initial Automas API staging package.
