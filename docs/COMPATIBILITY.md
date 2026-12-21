# Automas API — Compatibility Notes

## Preserved for existing ERP / e-commerce clients

- `POST /automasapi/authenticate` with Issabel AMI username/password (`admin` + `amiadminpwd`)
- Response fields: `access_token`, `expires_in`, `refresh_token`, `token_type`
- Legacy renew: `GET /automasapi/authenticate/renewtoken?refresh_token=…&access_token=…`
- Preferred renew: `POST /automasapi/authenticate/renewtoken` with JSON body
- Endpoint names, HTTP methods, and JSON payload shapes for trunks, routes, CoS, ring groups, queues, inbound routes, extensions, CDR, manager (click-to-call), and Apply Config
- Existing `/cdr/records` clients that omit `aggregate` and `collapse` still receive raw keyset pages; new fields such as `scanned_count` are additive
- Go CDR clients may use `/cdr/schema`, `/cdr/latest`, `/cdr/bounds`, `aggregate=logical_sessions`, and `POST /cdr/db-repair` with `confirm=apply-cdr-schema-repair` after installer provisioning. The Go client does not send the server approval secret; that secret is not treated as client approval
- SIP/trunk secrets returned to authenticated clients by default (no `include_secrets=1` required)

## Optional additions (non-breaking)

- Dedicated Automas API credentials (`automasapi_auth_user` + bcrypt hash)
- Trusted IP allowlists
- Auth rate limiting / lockout
- Dedicated least-privilege database user

## Remaining security risks (accepted for compatibility)

1. **Issabel AMI credential reuse for API login**  
   Automas API uses the existing Issabel AMI admin account (no separate Automas AMI user). Compromise of that password yields API admin capability. Prefer optional dedicated `automasapi_auth_*` credentials when clients can change.

2. **Legacy GET token renewal**  
   Refresh/access tokens may appear in reverse-proxy and Apache access logs. Prefer POST renew; disable with `automasapi_allow_legacy_get_renew=0` once clients are updated.

3. **Authenticated secret disclosure**  
   Any valid JWT can read SIP/trunk secrets. Protect tokens, TLS, and IP allowlists.

4. **Issabel package upgrades**  
   May restore `/var/www/html/pbxapi`. Installer and upgrade keep an Apache deny for that path; operators should monitor package updates.

## Unavoidable integration change

Base URL path changes from `/pbxapi` to `/automasapi`.  
Clients must point to `https://PBX_DOMAIN/automasapi` (or a reverse-proxy equivalent). Authentication payloads otherwise remain compatible.
