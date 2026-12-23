# Automas API — Compatibility Notes

## Preserved for existing ERP / e-commerce clients

- `POST /pbxapi/authenticate` with Issabel AMI username/password (`admin` + `amiadminpwd`). Existing `/automasapi` installs keep that path on update.
- Response fields: `access_token`, `expires_in`, `refresh_token`, `token_type`
- Legacy renew: `GET /pbxapi/authenticate/renewtoken?refresh_token=…&access_token=…`
- Preferred renew: `POST /pbxapi/authenticate/renewtoken` with JSON body
- Endpoint names, HTTP methods, and JSON payload shapes for trunks, routes, CoS, ring groups, queues, inbound routes, extensions, CDR, manager (click-to-call), and Apply Config
- Existing `/cdr/records` clients that omit `aggregate` and `collapse` still receive raw keyset pages; new fields such as `scanned_count` are additive
- Go CDR clients may use `/cdr/schema`, `/cdr/latest`, `/cdr/bounds`, `aggregate=logical_sessions`, and `POST /cdr/db-repair` with `confirm=apply-cdr-schema-repair` after installer provisioning. The Go client does not send the server approval secret; that secret is not treated as client approval
- SIP/trunk secrets returned to authenticated clients by default (no `include_secrets=1` required)
- Direct PBX CDR report clients (call-report-api contract) use `/callsummary`, `/calllogs`, `/callrecording` and `/calllivestatus` with the same parameters and success payloads. These endpoints are independent of the Go CDR `/cdr/*` endpoints, and both can be used together. Report date ranges are bounded by `automasapi_cdr_report_max_days`; omitted dates default to that recent window

## Optional additions (non-breaking)

- Dedicated Automas API credentials (`automasapi_auth_user` + bcrypt hash)
- Trusted IP allowlists, including IPv4, IPv6, and CIDR, managed with `automasapi-ctl trusted-ip`
- Auth rate limiting / lockout
- Dedicated least-privilege database user
- Optional HTTPS requirement (`automasapi-ctl https enable|disable`)
- Persistent security and firewall status through `automasapi-ctl security status` and `automasapi-ctl firewall status`
- Fail2ban protection for API authentication failures
- Automatic host privilege, SSH-key, persistence, account-change monitoring, executable-code protection, and `/admin/config.php` server-side authentication during install and update
- System and PBX service accounts are preserved unless extra UID 0 or dedicated-home campaign evidence confirms abuse. Name, group or low UID alone never classify an account as compromised
- Independent SSH, AMI, and MariaDB allowlists. API trusted IPs do not grant server administration access
- Optional `--apply-ssh-hardening` and `--apply-network-restrictions` after operator approval. Approved network restrictions keep SIP, RTP, WebRTC, HTTP, HTTPS, and ERP reachable

## Remaining security risks (accepted for compatibility)

1. **Issabel AMI credential reuse for API login**  
   Automas API uses the existing Issabel AMI admin account (no separate Automas AMI user). Compromise of that password yields API admin capability. Prefer optional dedicated `automasapi_auth_*` credentials when clients can change.

2. **Legacy GET token renewal**  
   Refresh/access tokens may appear in reverse-proxy and Apache access logs. Prefer POST renew; disable with `automasapi_allow_legacy_get_renew=0` once clients are updated.

3. **Authenticated secret disclosure**  
   Any valid JWT can read SIP/trunk secrets. Protect tokens, TLS, and IP allowlists.

4. **Issabel package upgrades**  
   May restore original `/var/www/html/pbxapi` files. Re-run `update.sh` after such package changes.

## Public URL

Fresh installs default to `https://PBX_DOMAIN/pbxapi` so existing ERP and CRM clients keep their current base path. An optional `--public-name` may be set only during a fresh install. Updates preserve the installed public URL.

### Web-root and AMI security

Web-root rules deny direct HTTP access to sensitive files, compiled templates, private theme helpers, and directory listings. Legitimate Issabel PHP routes stay available. AMI callers retain the existing endpoint and login flow. Application-mode Originate is limited to basic literal call applications. Optional `automasapi_originate_contexts` restricts requested contexts. Existing `/pbxapi` URLs, AMI credentials, ERP integrations, database records, themes, and trusted IP settings stay unchanged.
