# Automas API Installation Guide

**Product:** Automas API  
**Vendor:** Automas Technologies  
**Default public URL:** `https://PBX_DOMAIN/pbxapi`

## Directory layout

| Path | Purpose |
|------|---------|
| `/opt/automasapi/` | Private application source |
| `/var/www/html/pbxapi/` | Default public entry. Existing installs keep their current public directory |
| `/etc/automasapi/` | Protected configuration |
| `/var/lib/automasapi/` | Runtime data and install state |
| `/var/lib/automasapi/backups/` | Protected backups, retained to the configured limit |
| `/var/log/automasapi/` | Security and install logs |

## Install

```bash
cd /path/to/automasapi-vVERSION
sudo bash install.sh
# optional custom public name on a fresh install:
# sudo bash install.sh --public-name customapi
# optional trusted IPs and HTTPS:
# sudo bash install.sh --trusted-ip 203.0.113.10 --trusted-ip 2001:db8::/32 --enable-ip-filter --https
# migrate existing Apache API IP restrictions after review:
# sudo bash install.sh --migrate-apache-ips
# optional Automas Issabel theme:
# sudo bash install.sh --with-automas-theme
```

The installer detects the OS, Issabel, Apache, PHP, Asterisk, MariaDB and required packages. It verifies package checksums before changing server files, generates missing database/JWT/maintenance secrets, creates least-privilege database users, prepares compatible schema, enables the public API, configures log rotation and Fail2ban, applies web-root Apache protections, scans for confirmed webshells, and applies additive firewall allows for detected service ports. Fresh install and update require no routine post-installation commands. A failed install can be resumed with `sudo bash install.sh`. After health checks succeed, install and update remove downloaded archives, extracted packages, temporary files, unused Automas theme overlays, and excess backups, while keeping the original Issabel API backup and the latest rollback files.

AMI authentication uses the existing Issabel AMI admin account from `/etc/issabel.conf`.

Optional disruptive firewall policy changes require explicit operator approval:

```bash
sudo touch /var/lib/automasapi/install-state/firewall.approved
sudo bash install.sh --apply-firewall
```

## Automatic web-root security

Fresh install and update maintain a marked block in `/var/www/html/.htaccess` and a managed Apache companion file. Directory listing is disabled. HTTP access to `configs/`, `cache/`, `templates_c/`, and `var/` is denied. Sensitive files, compiled templates, logs, database files, backups, and private theme helpers are denied over HTTP. PHP execution is denied in `libs/`, static asset directories, and unused phone drop directories. Authenticated `captures/`, ordinary Issabel login, provisioning, WebRTC, modules, themes, API, CSS, images, fonts, and JavaScript remain available. Managed `.htaccess` files stay root-owned. Apache syntax and local HTTP probes must succeed; a failed check restores the previous web-root rules and stops the install. Host-wide protective rules stay in place across API rollback or uninstall.

The installer hashes files in `/var/www/html` and `/opt/automasapi` and inspects PHP content, including renamed copies of known webshells. Only known hashes and campaign signatures move to root-only `/var/lib/automasapi/quarantine`. Legitimate Issabel files and other suspicious files, including name-only matches, are reported and not deleted. Install and update also remove known campaign persistence from cron, `rc.local`, and a malicious `/opt/update.sh` service, preserve host evidence, record an integrity baseline, and write a bounded incident report. Removing known webshells or persistence is not treated as proof that a previously compromised server is clean.

Install and update also audit Linux, sudo, SSH, Issabel GUI, MariaDB, AMI, ARI, SIP/PJSIP, and API accounts. Only `root` may keep a usable UID 0 login. Confirmed extra UID 0 accounts are locked, expired, denied SSH, and removed from sudo and wheel, with evidence preserved. Console `root` access stays available. Legitimate administrators are kept and are not disabled solely because they have sudo. Legitimate Rocky Linux and Issabel system accounts are identified by the combination of name, UID and home directory. They are not treated as compromised because of username, group membership or low UID. Shared homes such as `/`, `/sbin` and `/root` are not scanned as private account homes. If a previous run expired or denied a matching system account, install and update restore the default shell, expiry and SSH deny state without unlocking the account. Uncertain administrator or service findings are reported for review. Security operations log progress and stop bounded scans instead of hanging. The hourly monitor uses the same account safeguards. Confirmed unauthorized sudoers lines are removed only after `visudo` accepts the candidate file. Tampered `authorized_keys` files are quarantined and rewritten to keep approved key lines, including keys that use option prefixes. Confirmed Kmod Manager units, XMRig files, `ld.so.preload` libraries, swfix startup lines, and the unauthorized daily reboot cron are quarantined when content confirms the campaign. Name-only matches stay in place. Account, group, sudoers, filesystem, and `/admin/config.php` protections are rechecked by the hourly security timer.

Unauthenticated `/admin/config.php` access is blocked by Issabel server-side authentication. Unauthenticated handlers return HTTP 403, PBX secrets and the extension map are withheld, and the login page remains available. Authenticated Issabel GUI access is unchanged. Direct root SSH login and password authentication are disabled only after a named administrator with sudo and an approved SSH key is present, a separate working administrator session is verified, and the operator passes `--apply-ssh-hardening`. `automasapi-ctl admin prepare` can create the named account and install the key. Sudo is never granted automatically. Emergency console access stays available. SSH ports are detected from effective sshd configuration, included files and active listeners. Fail2ban and installer-managed firewall allows follow those ports, and port 22 is not opened unless it is in use. Firewall backend detection distinguishes firewalld, native nftables and iptables-nft compatibility, then applies additive IPv4 and IPv6 allows without flushing rules. API trusted IPs never grant SSH, AMI, or MariaDB access. Independent allowlists are `/var/lib/automasapi/install-state/approved-ssh-ips`, `approved-ami-ips`, and `approved-mariadb-ips`. A legacy `approved-admin-ips` file is used only when the matching independent list is empty. AMI, MariaDB, and SSH network restrictions stay unchanged until those independent lists contain addresses and `--apply-network-restrictions` is approved. After that approval, each service is limited to its own list plus localhost, and the current SSH client is added to the SSH list to prevent lockout. Unused MariaDB remote root grants are inventoried and removed only after `--apply-mariadb-hardening`. Local-only AMI can be bound to localhost after `--apply-ami-hardening` or approved network restrictions. SIP, RTP, WebRTC, IAX, HTTP, HTTPS, and ERP paths remain open. A failed firewall or SSH listener check restores the previous firewall state. Install and update print applied, pending and failed security changes. Install and update also restore root ownership and remove group, world, and ACL write from executable code directories, while leaving PBX runtime directories writable. Fail2ban is enabled and restarted if stopped. A trusted integrity baseline is not written on a previously compromised host unless `/var/lib/automasapi/install-state/recovery.verified` exists after verified clean recovery. Optional `automasapi_security_alert_url` sends external alerts when configured. Install and update finish only after administrator and PBX health checks succeed.

## Audit remediation controls

`install-hardening.sh` runs after the host security phase on every install and update, then again from the hourly `automasapi-security.timer`. Each step is verified independently. A failed step restores its previous state and is reported as `FAILED` without stopping the install. PHP, Asterisk and other PBX runtime packages are never upgraded, and Asterisk, MariaDB and active calls are never restarted. Apache and php-fpm are only gracefully reloaded after a successful configtest.

| Control | Default | Approval needed for |
|---|---|---|
| Security advisories | Detect hourly; auto-patch `shadow-utils` advisories (RLSA-2026:121604) on install/update | Any other advisory: `automasapi-ctl security patch --advisory ID --confirm` or `--apply-advisory ID` |
| ModSecurity + OWASP CRS | DetectionOnly, audit log capped at 50 MB | Blocking: `automasapi_modsecurity=on` plus `--enable-modsecurity-blocking` |
| Web headers / cookies / CSP | Applied; CSP report-only | HSTS: `automasapi_hsts=1` |
| CSRF origin check | Report to `/var/log/httpd/automas-csrf.log` | Enforcement: `automasapi_csrf_origin_check=enforce` plus `--apply-csrf-enforcement` |
| jQuery backports | Applied to vulnerable copies | — |
| External scripts | Inventory only | Removal: `--remove-external-scripts` |
| Auditd rules | Applied and reloaded if missing | — |
| AMI / MariaDB allowlists | Additive from config | AMI per-user ACLs: `--apply-ami-hardening`; firewall limits: `--apply-network-restrictions` |
| Authentication audit | Hourly to `/var/log/automasapi/auth-audit.log` | — |

Advisory status comes from `dnf updateinfo` and package changelogs. Rocky Linux backports fixes into the same upstream version with a new release number, so version strings are never compared. Add external scanner results as `automasapi_scanner_findings=package:CVE-ID,...`; `automasapi-ctl security advisories` then reports whether the installed build carries a vendor fix. Packages are patched with `dnf upgrade-minimal` with protected packages excluded. The previous builds are kept for rollback, and account checks run afterwards. `needs-restarting` output is only reported. Check status with `automasapi-ctl security advisories --refresh`.

Header changes use `setifempty`, so stricter values that Issabel, modules or the API directory already send are kept. The API keeps `X-Frame-Options DENY` and `Referrer-Policy no-referrer`. Browsers send CSP violation reports to `POST <public path>/cspreport`. That endpoint is subject to the API trusted-IP filter when the filter is enabled.

ModSecurity is installed only when Apache 2.4, at least 512 MB free on `/var/log`, at least 256 MB available memory and a passing configtest are confirmed. The vendor `mod_security.conf` is switched to DetectionOnly. Credentials, tokens, `Authorization` and session cookies are excluded from rule inspection and sanitized in the audit log.

Rollback for these controls:

```bash
sudo automasapi-ctl security hardening rollback --confirm             # files only
sudo automasapi-ctl security hardening rollback --packages --confirm  # also remove ModSecurity and undo advisory patches
sudo automasapi-ctl security hardening apply --confirm                # re-enable later
```

AMI keeps the existing authenticated URLs and JSON response shape. Header injection, unsafe Originate arguments, arbitrary applications, and unsafe GetVar expressions are rejected. Optional `automasapi_originate_contexts` restricts requested contexts. Empty contexts preserve existing integrations.

## Update

```bash
sudo bash update.sh
```

Updates from previous RC packages preserve the existing public URL, credentials, JWT, AMI settings, IP allowlists and valid database secrets. `upgrade.sh` calls `update.sh`. Cleanup and backup retention run automatically at the end of a successful update.

## Management CLI

```bash
sudo automasapi-ctl version
sudo automasapi-ctl status
sudo automasapi-ctl health
sudo automasapi-ctl rollback --list
sudo automasapi-ctl rollback --latest --confirm
sudo automasapi-ctl trusted-ip list
sudo automasapi-ctl trusted-ip add 203.0.113.10 2001:db8::10
sudo automasapi-ctl trusted-ip remove 203.0.113.10
sudo automasapi-ctl trusted-ip status
sudo automasapi-ctl trusted-ip enable
sudo automasapi-ctl trusted-ip disable
sudo automasapi-ctl https enable
sudo automasapi-ctl https disable
sudo automasapi-ctl https status
sudo automasapi-ctl security status
sudo automasapi-ctl security report
sudo automasapi-ctl security monitor
sudo automasapi-ctl security advisories --refresh
sudo automasapi-ctl security patch --advisory RLSA-2026:121604            # dry run
sudo automasapi-ctl security patch --advisory RLSA-2026:121604 --confirm
sudo automasapi-ctl security patch --advisory RLSA-2026:121604 --rollback --confirm
sudo automasapi-ctl security hardening status
sudo automasapi-ctl security allow ami list
sudo automasapi-ctl security allow ami add 203.0.113.20
sudo automasapi-ctl security allow mariadb add 203.0.113.30
sudo automasapi-ctl security audit
sudo automasapi-ctl firewall status
sudo automasapi-ctl admin status
# sudo automasapi-ctl admin prepare --user opsadmin --pubkey /root/opsadmin.pub
# sudo automasapi-ctl admin verify --user opsadmin
sudo automasapi-ctl theme install
sudo automasapi-ctl theme update
sudo automasapi-ctl theme status
sudo automasapi-ctl theme restore
sudo automasapi-ctl theme cleanup --confirm
```

The Automas Issabel theme is optional for public installs that still use a stock Issabel theme. When Automas theme management is enabled, or when `automas_issabel` is already the active theme, install and update create `automas_issabel` from the detected native Issabel theme and then apply Automas CSS, logos, favicon, browser titles, login text, headers, footers, dashboard headings, theme-related messages, company branding, and the password visibility toggle. Theme install and update also suppress automatic Issabel registration popups, promotional banners and Patreon prompts. Unused Issabel Network License and Monitor notifications are hidden only when those optional modules are not in use. Legitimate security alerts, license enforcement, GPL attribution and native PBX functions stay visible. Fresh installs and updates copy the complete managed image set so both paths show the same official login logo, sidebar logo, and favicon. Login and signed-in templates initialize branding variables directly, so company name and product name render even when Smarty include scope would otherwise drop them. User-visible product text uses Automas PBX and company text uses Automas Technologies, both loaded from `/etc/automasapi/theme.conf`. Required Issabel copyright and GPL attribution remain, without promotional Issabel branding. Translation keys plus internal identifiers stay unchanged. Complete adopted themes are kept in place and receive the same branding corrections. Incomplete packaged themes from earlier releases are rebuilt automatically. The native theme is archived before activation so automatic recovery can restore a complete copy if the page returns HTTP 500, has no login form, or does not render the configured branding and image files. API health checks validate a real PHP route such as `/authenticate`, not only the static landing page. After a successful Automas activation, unused public themes including `tenant` are removed, and one recoverable native theme is kept outside the web root. `theme restore` returns Issabel to the previously active theme from that archive. Install and update also scan PHP-like files for known webshell signatures and quarantine confirmed matches outside the web root without executing them. Suspicious unmatched files are reported and preserved.

Trusted IP rules apply only to API access. SIP, RTP, AMI, WebRTC and SSH firewall rules stay unchanged. Enabling the filter or removing an address is refused when the current SSH operator address would lose API access.

## Uninstall

```bash
sudo touch /var/lib/automasapi/install-state/uninstall.approved
sudo ./uninstall.sh
```

When the install replaced `/var/www/html/pbxapi`, uninstall restores the original Issabel API from the preserved original backup.

## Rollback

```bash
sudo bash rollback.sh --latest --confirm
```

Updates and rollbacks keep the current trusted IP and HTTPS settings. `--restore-config` restores an earlier configuration snapshot. `--restore-hardening` restores files changed by the audit remediation controls. You can use it with `--latest` or `--backup`, or on its own. Add `--hardening-packages` to also remove ModSecurity and undo advisory patches.
