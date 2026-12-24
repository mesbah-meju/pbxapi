# Automas API changelog

## 1.0.2 — 2026-12-22

Final stable release for Issabel 5.

- Install, update and the hourly monitor detect security advisories from `dnf updateinfo`, including the pending shadow-utils advisory RLSA-2026:121604. Status comes from the vendor's advisory metadata and package changelogs, so Rocky backports are recognized without comparing upstream version strings, and scanner findings listed in `automasapi_scanner_findings` are checked the same way. Only advisories whose packages are all on the auto-patch list (`shadow-utils` by default) are applied during install and update, with `upgrade-minimal`, local copies of the previous builds, account checks afterwards and automatic rollback on failure. PHP, Asterisk, Issabel, MariaDB, httpd, OpenSSH, OpenSSL, glibc, systemd and kernel packages are always excluded. No service is restarted, and services that still use old libraries are only reported. Other advisories need `automasapi-ctl security patch --advisory ID --confirm` or `--apply-advisory ID`.
- ModSecurity with the OWASP Core Rule Set is installed in DetectionOnly mode after Apache, disk and memory compatibility checks. Passwords, tokens, the `Authorization` header and session cookies are excluded from inspection and logs. The request body limit follows the configured upload size, and the audit log is capped (50 MB by default). If configtest, the GUI/API response checks or the attack probe fail, ModSecurity is removed and Apache is restored. An operator-managed ModSecurity installation is left alone. Blocking requires `automasapi_modsecurity=on` plus `--enable-modsecurity-blocking`.
- The web root sends `X-Content-Type-Options`, `X-Frame-Options SAMEORIGIN`, `Referrer-Policy`, `Permissions-Policy` and a report-only Content Security Policy. Stricter headers that Issabel, modules or the API already send are kept. Apache and PHP no longer disclose their versions, and TRACE is disabled. Issabel and PHP session cookies get `HttpOnly`, `SameSite=Lax`, and `Secure` on HTTPS, and PHP uses strict session mode. CSP violations go to the new rate-limited `POST /cspreport` endpoint and `/var/log/automasapi/csp-report.log`. Cross-origin GUI POSTs are logged by path only for CSRF review, and the `CHECKREFERER` setting is recorded; enforcement needs `--apply-csrf-enforcement`. Changes take effect through a graceful Apache reload and are reverted if any GUI or API response code changes.
- Legacy jQuery copies under `/var/www/html` receive API-compatible backports for CVE-2015-9251, CVE-2019-11358 and CVE-2020-11022/11023 after the patched file is confirmed to be served. Vulnerable jQuery UI, Bootstrap and moment copies are inventoried for vendor updates. Third-party `<script src>` references are inventoried and are removed from templates only with `--remove-external-scripts`. The Automas package itself loads no external scripts.
- SSH ports come from `sshd -T`, `Include` files that are actually loaded, IPv6 `ListenAddress` entries, live sshd sockets and `sshd.socket`. The effective firewall backend is the one actually filtering traffic: running firewalld, an active iptables or nftables service, a native nftables input chain, or populated or default-deny iptables INPUT chains. Fail2ban SSH bans target the detected ports with a ban action for that backend through `/etc/fail2ban/jail.d/zz-automas-sshd.local`, and Fail2ban reloads only when the jail changes. API bans stay limited to HTTP(S) ports even with the stock action.
- Installer helpers, the management CLI, systemd units, audit rules, Fail2ban jails, logrotate and managed Apache/PHP files are kept root-owned and not group or world writable. Release archives are built root-owned, and release extracts are normalized before anything runs as root. Health checks fail if any of these paths is writable by another account.
- Auditd persistently monitors user accounts and account tools, sudoers, SSH configuration and keys, cron, systemd units, startup and preload files, Apache/PHP configuration, Issabel web code, the Automas API and PBX access configuration. Missing paths are skipped so the rule load never stops. Successful web-code writes by the web runtime user outside PBX runtime directories raise hourly alerts, and missing rules are reloaded automatically.
- `automasapi_ami_trusted_ips` and `automasapi_mariadb_trusted_ips` (or `automasapi-ctl security allow`) feed the independent AMI and MariaDB allowlists. Remote AMI and MariaDB peers are recorded hourly, and approved network restrictions are deferred while any active peer is missing from its allowlist. With `--apply-ami-hardening`, AMI users that accept any address are limited to localhost plus approved addresses, and the change is undone if a local AMI login fails. MariaDB bind changes are only reported because they need a restart.
- SSH, Issabel GUI, AMI and API logins are recorded hourly as success or failure in `/var/log/automasapi/auth-audit.log` (root-only, capped). Passwords, tokens and key fingerprints are never recorded. Unknown usernames are not stored. The API logs unknown login names as a keyed fingerprint, scrubs bearer and JWT-like values from security log entries, records token renewals, and logs expired refresh tokens without triggering Fail2ban.
- All of these controls run during normal install and update, in the hourly monitor and in health checks, and appear in the security change report. `automasapi-ctl security hardening rollback --confirm` or `rollback.sh --restore-hardening --confirm` restores the original files, and `--packages` also removes ModSecurity and undoes advisory patches. The security monitor may use up to 512 MB of memory for advisory metadata. Existing commands and options are unchanged, and the new `security` subcommands and install flags are additive. Application version stays 1.0.2.
- Direct PBX CDR reports are available at `/callsummary`, `/calllogs`, `/callrecording` and `/calllivestatus`, with the same parameters and payloads as the standalone call-report API. They run alongside the Go CDR `/cdr/*` endpoints, which keep their contract and response format. Reports use a new installer-managed read-only database account (`SELECT` on `cdr` and temporary tables only, at most 4 concurrent connections by default) instead of MySQL root. Date ranges are bounded (92 days by default), statements are time-limited, and database errors are logged instead of returned. Recordings require the `recordings` or `admin` permission, must belong to the requested extension, are restricted to the recording directory, and are audit-logged. Live status requires the `ami` permission. Application version stays 1.0.2.
- Automas theme install and update suppress automatic Issabel registration popups, promotional banners and Patreon prompts. Unused Issabel Network License and Monitor notifications are hidden only after those optional modules are confirmed unused. Legitimate security alerts, license enforcement, GPL attribution and native PBX functions stay in place.
- SSH ports are detected from effective sshd configuration, included files and active listeners, including custom and multiple ports. Fail2ban SSH protection and installer-managed firewall allows follow those ports. Port 22 is not opened unless it is actually in use. Existing SSH sessions stay connected.
- Firewall backend detection distinguishes firewalld, native nftables and iptables, including iptables-nft compatibility. Additive IPv4 and IPv6 allows are applied without flushing rules or opening AMI, MariaDB or other unused services. SIP, RTP, WebRTC, IAX, HTTP and HTTPS stay available. Rule changes are persisted when the host already uses persistent firewall files.
- MariaDB remote `root@%` and other remote administrative grants are inventoried before any change. Unused remote root accounts are removed only after `--apply-mariadb-hardening`, with restricted alternative accounts created when a remaining integration still needs remote access. Local administration and PBX database connectivity are preserved.
- AMI usage is classified as local or remote. Local-only AMI can be bound to localhost after `--apply-ami-hardening` or approved network restrictions. Remote AMI stays available only through the independent AMI allowlist. Existing credentials and ERP/CRM integrations are preserved.
- Direct root SSH and password login stay enabled until a named sudo administrator with an approved SSH key is present and a separate working administrator session is verified. `automasapi-ctl admin prepare` can create the named account and install a key, and never grants sudo automatically. Emergency console access remains available.
- Install, update and the management CLI report applied, pending and failed security changes. Non-disruptive corrections apply automatically. Disruptive network, credential and SSH changes stay approval-gated, with rollback, lockout protection, monitoring and cleanup retained. Application version stays 1.0.2.
- Install, update and the hourly security monitor now distinguish legitimate Rocky Linux and Issabel system accounts, PBX service accounts, authorized administrators and confirmed malicious accounts. Accounts are not classified as compromised solely by username, group membership or low UID. Extra UID 0 aliases remain disabled. Confirmed dedicated-home campaign accounts are remediated automatically. Uncertain findings are reported for review. Shared system homes such as `/`, `/sbin` and `/root` are never recursively scanned as account homes, which previously expired `daemon`, `dbus`, `polkitd`, `sssd`, `nobody` and related service accounts and hung the installer. Damaged system-account shells, expiry dates and SSH deny entries are restored when the trusted name, UID and home still match. Persistence quarantine clears immutable flags on confirmed artifacts such as a disguised XMRig binary. Security phases log progress and use bounded execution time.
- Install and update no longer abort after enabling the security timer on Rocky Linux. Privilege auditing now records `wheel` and `sudo` independently, so a missing `sudo` group cannot stop the remaining security operations, final health checks, success report, or installer cleanup. Interrupted installs can still resume.
- Install and update now audit Linux, sudo, SSH, Issabel GUI, MariaDB, AMI, ARI, SIP/PJSIP, and API accounts. Confirmed extra UID 0 accounts are locked, expired, denied SSH, and stripped of sudo while legitimate administrators and console `root` stay available. Named administrators are not disabled solely for sudo. Campaign-confirmed sudoers entries are removed only after `visudo`. Tampered `authorized_keys` files keep approved keys, including option-prefixed keys. Confirmed Kmod Manager, XMRig, preload, swfix, campaign systemd/cron/startup, and unauthorized reboot-cron artifacts are quarantined. Direct root SSH and password login stay enabled unless named-admin key access is verified and `--apply-ssh-hardening` is approved. SSH, AMI, and MariaDB use independent allowlists in `approved-ssh-ips`, `approved-ami-ips`, and `approved-mariadb-ips`. API trusted IPs never grant server administration access. Network restrictions still require `--apply-network-restrictions`, keep the current SSH client, and restore the previous firewall if the SSH listener check fails. Unauthenticated `/admin/config.php` requests now require Issabel server-side authentication; handlers return 403, PBX secrets are withheld, and the login page stays available. Footer redaction remains as a second control. Apache and Asterisk cannot create or modify executable code in protected directories; ownership, group write, ACLs, and writable parents are corrected while recordings, cache, templates, spool, MOH, sounds, `/etc/asterisk`, and Automas runtime directories stay writable. Fail2ban is re-enabled if stopped, and auditd watches cover accounts, sudoers, SSH, systemd, PHP, and PBX files. A trusted integrity baseline is never recorded on a previously compromised host unless `recovery.verified` exists after verified clean recovery. Dynamic SQL identifiers in trunks, queues, extensions, inbound routes, and boss/secretary tables are allowlisted. Application version stays 1.0.2.
- Install and update now deny HTTP access to Issabel `configs/`, `cache/`, `templates_c/`, and `var/`, deny PHP execution in `libs/`, phone drop directories, and static admin assets, and keep authenticated `captures/`, login, provisioning, WebRTC, modules, themes, and `/pbxapi` reachable. Managed `.htaccess` files stay root-owned and are restored if the Automas block is removed.
- Malware scanning remains hash- and content-based across the web root and private API directory, including the confirmed campaign hashes and signatures. Files named `some.php` or other leftover names are reviewed, not deleted, unless content or hashes confirm malware.
- Install and update record a protected integrity baseline, auditd watches, service inventory, writable-code and package-drift findings, unexpected UID 0 accounts, SSH key anomalies, and Asterisk `live_dangerously` / AMI bind exposure. Disruptive firewall, SSH, AMI, and service changes still require explicit approval. A previously compromised server is not declared clean after quarantine.
- Install and update manage `/var/www/html/.htaccess` and Apache web-root protections with local HTTP validation and recovery. Existing Apache settings and legitimate Issabel routes are preserved.
- Content-based malware scanning covers the web root and private API directory, including renamed copies of the previously identified `atob.php`, `ajax.php`, and `h.php` webshells. Only known hashes and campaign signatures are quarantined. Legitimate Issabel modules, ionCube loaders, and installer scripts are not treated as malware, and suspicious files are left in place.
- Install and update remove known campaign persistence from cron, `rc.local`, and a malicious `/opt/update.sh` service. Empty leftover webshell filenames are quarantined. Persistence cleanup is not treated as proof that a previously compromised server is clean.
- AMI requests reject injected headers. Originate arguments and applications are validated. Optional approved contexts restrict dialplan routing. Database CLI identifiers are restricted to literal names.
- Runtime, quarantine, backup, and credential files keep restricted ownership. Fail2ban API bans stay scoped to HTTP(S). Firewall changes remain additive and do not open AMI or disrupt SIP, RTP, WebRTC, or SSH.
- Application version stays 1.0.2. Fresh installs copy the detected native Issabel theme and then apply Automas CSS, logos, favicon, and the password visibility toggle. Incomplete packaged themes from earlier releases are rebuilt automatically.
- Login and authenticated templates initialize Automas branding variables in the page itself so company name, product name, logos, and favicon render on both the login screen and the signed-in interface.
- Fresh installs and updates deploy the full managed image set, including the official login logo, sidebar logo, favicon, and the remaining theme images.
- The native Issabel Lottie login artwork is replaced with the official Automas logo. Browser titles, login text, dashboard headings, menus, and About dialogs use Automas PBX and Automas Technologies from `/etc/automasapi/theme.conf`.
- Required Issabel copyright and GPL attribution remain, without promotional Issabel branding. Translation keys, internal identifiers, Issabel source, API contracts, AMI credentials, and PBX data stay unchanged.
- Theme activation succeeds only after the rendered login page shows the configured branding and the login logo, sidebar logo, and favicon are present and reachable. HTTP 500, a missing login form, or failed branding validation restores the archived native theme. API and PBX services stay in place.
- After a validated Automas activation, unused public themes including `tenant` are removed, and one recoverable native theme is kept outside the web root. Quarantine is not treated as proof that a previously compromised server is clean.
- API health checks validate a real PHP route instead of the static landing page. Installer cleanup and backup retention stay automatic.

## 1.0.1 — 2026-12-21

Stable update for Issabel 5.

- Login uses the updated Automas logo from the current theme package.
- Install and update copy the login logo onto managed Automas themes so existing servers receive the new image automatically.

## 1.0.0 — 2026-12-21

Stable release for Issabel 5.

- Login keeps the compact Automas card, transparent logo, and a password visibility toggle. Passwords stay hidden by default and the login form submits as before.
- The password toggle script is loaded once, binds a single click handler, and is refreshed idempotently on install and update.
- Managed theme updates overlay only stylesheets referenced by the installed templates, then remove unused Automas CSS overlays, temporary theme files, downloaded archives, extracted packages, and outdated installer copies.
- Backup retention stays bounded. The original Issabel API backup and the latest rollback backups are preserved.
- Updates from previous RC packages keep existing credentials, public URL, PBX configuration, API endpoints, database records, and security settings.
- Release packages ship production files only. Maintainer tooling, local archives, and development reports stay out of the archive.

## 1.0.0-rc.6 — 2026-12-21

Staging release for Issabel 5.

- Login is a compact, vertically centered sign-in card with a correctly sized Automas logo, readable footer, and no collapsed-margin white strip.
- Dashboard applets are consistent navy-accented cards with balanced columns. Chart tables, jqPlot legends, graphs, and embedded widgets are excluded from admin table rules.
- Sidebar search, active states, logo sizing, and the inline header height are corrected against the live Neon markup.
- The Automas favicon and `/favicon.ico` cache headers are applied only when Automas theme management is enabled. Public API install and update leave the existing PBX favicon and Apache settings unchanged.
- Theme CSS remains scoped to actual Issabel selectors. JavaScript, PHP, Smarty templates, and module behavior are unchanged.

## 1.0.0-rc.5 — 2026-12-21


Staging release for Issabel 5.

- Issabel theme detection now reads the live GUI theme from the settings database instead of falling back to `default`.
- Existing unmanaged `automas_issabel` installations are adopted in place and receive the modern CSS without replacing templates, JavaScript, or PHP.
- Install and update apply the navy sidebar and light workspace automatically whenever Automas theme management is enabled or `automas_issabel` is already active.
- Managed stylesheets are replaced cleanly on update, with favicon cache handling, Smarty cache clearing, and Issabel theme activation.
- Unused themes can be removed only after operator approval, keeping `tenant` and the Automas theme.
- Apache restriction detection ignores Automas sensitive-file `.htaccess` denies and records genuine legacy restrictions before deployment.
- Public `/pbxapi`, AMI credentials, JWT secrets, trusted IPs, HTTPS settings, database indexes, and ERP/CRM compatibility remain preserved.

## 1.0.0-rc.4 — 2026-12-21

Staging release for Issabel 5.

- File copies install `bootstrap.php` as a file, including recovery from a previous directory copy.
- Configuration validation ignores commented `CHANGE_ME` placeholders.
- OS detection no longer overwrites the application `VERSION` value.
- The invalid `information_schema` maintenance grant is no longer applied.
- Installed management files include `VERSION` and `manifest.json`.
- Activation resume no longer repeats deployment, credential provisioning, or migrations.
- Apache `LimitRequestFields`, `LimitRequestFieldSize`, and `LimitRequestLine` are no longer written in Directory context.
- Existing Apache API IP restrictions are detected and migrated only with operator approval.
- The original Issabel API backup is preserved across retries, updates, and backup retention.
- Health checks verify PHP files, Apache reload success, and API accessibility before activation succeeds.
- Failed installations can resume without repeating completed work.
- Installer cleanup runs only after successful activation.
- Optional Automas Issabel theme management is available with `install.sh --with-automas-theme` and `automasapi-ctl theme install|update|status|restore`.
- Theme branding is loaded from `/etc/automasapi/theme.conf`, including company name, logos, website, colors, and the current copyright year.
- Public API install and update leave the current Issabel theme unchanged unless the Automas theme is explicitly requested or already managed.
- The Automas Issabel theme uses a redesigned login, sidebar, header, and module workspace while keeping the original Automas logos and `favicon.ico`.
- Theme templates, PHP helpers, and branding configuration files are denied over HTTP.
- The admin panel stylesheet uses a centralized CSS override file for typography, spacing, sidebar, header, tables, forms, and responsive layout.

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
