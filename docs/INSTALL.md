# Automas API Installation Guide

**Product:** Automas API  
**Vendor:** Automas Technologies  
**Public URL:** `https://PBX_DOMAIN/automasapi`

## Directory layout

| Path | Purpose |
|------|---------|
| `/opt/automasapi/` | Private application source (not writable by PHP) |
| `/var/www/html/automasapi/` | Public entry and landing page only |
| `/etc/automasapi/` | Protected configuration |
| `/var/lib/automasapi/` | Runtime data (rate limits, install state) |
| `/var/lib/automasapi/backups/` | Protected backups |
| `/var/log/automasapi/` | Security and install logs |

## Prerequisites

- Issabel 5 / Rocky Linux 8
- Apache with `mod_rewrite`
- PHP 7.4+
- MariaDB/MySQL
- Root shell on the PBX host
- Trusted backend IP list for ERP / e-commerce clients

## Install

Prefer a verified GitHub release archive (`docs/DISTRIBUTION.md`). From an extracted package:

```bash
cd /path/to/automasapi-vVERSION
chmod +x install.sh update.sh uninstall.sh rollback.sh verify-release.sh bin/automasapi-ctl
sudo bash install.sh
```

Edit `/etc/automasapi/automasapi.conf`:

1. Set `automasapi_db_user` / `automasapi_db_pass` (dedicated DB user, not root).
2. Set `automasapi_jwt_secret` (Base64 of ≥32 random bytes).
3. Set `automasapi_allowed_ips` to trusted backends.
4. Optionally set dedicated `automasapi_auth_user` / `automasapi_auth_hash`.
5. CDR maintenance credentials and the unique approval secret are provisioned automatically. Repair still requires an authenticated administrator and explicit confirmation (`confirm=apply-cdr-schema-repair` or the Automas JSON approval fields). See `docs/CDR_REPAIR.md`.

AMI authentication and AMI operations use the existing Issabel AMI admin account from `/etc/issabel.conf` (`admin` + `amiadminpwd`). The installer does not create AMI users, set AMI passwords, or change AMI permissions.

Apply DB grants (optional automation):

```bash
sudo AUTOMASAPI_APPLY_DB=1 ./install.sh
```

Activate only after explicit approval:

```bash
sudo touch /var/lib/automasapi/install-state/activation.approved
sudo ./install.sh --activate
```

Remove the legacy API directory only after verification:

```bash
sudo touch /var/lib/automasapi/install-state/legacy-removal.approved
sudo ./install.sh --remove-legacy
```

## Update (existing installations)

```bash
sudo bash update.sh
# or: sudo automasapi-ctl update --package /path/to/automasapi-vVERSION
```

Preserves `/etc/automasapi/automasapi.conf` (credentials, JWT, trusted IPs, CDR repair), Issabel AMI credentials, API database grants, and PBX data. Missing CDR keys are appended only when absent. The dedicated CDR maintenance account, table-level grants, and approval secret are provisioned when missing; existing secrets are never overwritten. Backs up the previous tree and re-applies the legacy HTTP deny if a package manager restores `/var/www/html/pbxapi`.

`upgrade.sh` remains as a compatibility wrapper that calls `update.sh`.

## Management CLI

```bash
sudo automasapi-ctl version
sudo automasapi-ctl status
sudo automasapi-ctl health
sudo automasapi-ctl rollback --list
sudo automasapi-ctl rollback --latest --confirm
```

## Uninstall

```bash
sudo touch /var/lib/automasapi/install-state/uninstall.approved
sudo ./uninstall.sh
```

Does not automatically re-enable legacy API HTTP access.

## Rollback

```bash
sudo bash rollback.sh --latest --confirm
# or: sudo automasapi-ctl rollback --backup /var/lib/automasapi/backups/update-… --confirm
```

Restores `/opt/automasapi` and `/var/www/html/automasapi` from a protected backup.  
Config restore requires `--restore-config`. Legacy HTTP is never re-enabled automatically.

## Package checksums

Release packages should populate `checksums.sha256` with SHA-256 digests for distributable files. When digests are present, `install.sh` verifies them before activation. When absent, the installer records a post-install inventory under `/var/lib/automasapi/install-state/`.
