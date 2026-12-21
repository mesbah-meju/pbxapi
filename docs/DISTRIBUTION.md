# Automas API — GitHub Distribution

**Product:** Automas API  
**Vendor:** Automas Technologies  
**Current stable tag:** `v1.0.2-build.3`

## Initial GitHub repository setup

1. Create a private GitHub repository for Automas API.
2. Push this tree (excluding secrets, `dist/`, and live config).
3. Enable Actions and grant `contents: write` for the Release workflow (default for `GITHUB_TOKEN` with the workflow permissions block).
4. Optional GPG signing secrets (repository Settings → Secrets):
   - `AUTOMASAPI_GPG_PRIVATE_KEY` — armored private key
   - `AUTOMASAPI_GPG_KEY_ID` — key id / fingerprint
   - `AUTOMASAPI_GPG_PASSPHRASE` — if the key is protected
5. Commit the public key as `keys/automasapi-release-public.asc` when available (never private keys).

## Creating a release

1. Keep `VERSION` at `1.0.2`, set `BUILD` (already `3` for this corrected build), and update `CHANGELOG.md`.
2. Commit and push to the default branch.
3. Create and push an annotated tag:

```bash
git tag -a v1.0.2-build.3 -m "Automas API 1.0.2 build 3"
git push origin v1.0.2-build.3
```

4. GitHub Actions runs `.github/workflows/release.yml`:
   - Validates `manifest.json` coverage
   - Builds `dist/automasapi-v1.0.2-build.3.tar.gz`
   - Writes `.sha256` checksum
   - Signs with GPG when secrets are configured
   - Publishes a GitHub Release with assets and install notes
   - Leaves the original `v1.0.2` and `v1.0.2-build.2` archives unchanged

Local maintainer build (no publish):

```bash
bash scripts/validate-manifest.sh
bash scripts/build-release.sh --version 1.0.2 --build 3
AUTOMASAPI_GPG_KEY_ID=… bash scripts/sign-release.sh dist/automasapi-v1.0.2-build.3.tar.gz
```

## Secure download of private release assets (PuTTY / Windows)

Private repositories require authentication. Prefer a fine-scoped personal access token (classic `repo` or fine-grained read access to Releases).

### Option A — GitHub CLI on the operator workstation

```bash
gh auth login
gh release download v1.0.2-build.3 -R OWNER/REPO \
  -p "automasapi-v1.0.2-build.3.tar.gz*" \
  -p "automasapi-v1.0.2-build.3-*.txt"
```

### Option B — curl with token, then PSCP to the PBX

On Windows (PowerShell), download with a token header (do not log the token):

```powershell
$Token = Read-Host "GitHub token" -AsSecureString
$BSTR = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Token)
$Plain = [Runtime.InteropServices.Marshal]::PtrToStringAuto($BSTR)
$H = @{ Authorization = "Bearer $Plain"; Accept = "application/octet-stream" }
# Resolve asset URLs via the Releases API, then:
Invoke-WebRequest -Headers $H -Uri "<asset-api-url>" -OutFile automasapi-v1.0.2-build.3.tar.gz
```

Transfer to the PBX with PuTTY PSCP:

```text
pscp automasapi-v1.0.2-build.3.tar.gz automasapi-v1.0.2-build.3.tar.gz.sha256 root@PBX_HOST:/root/automasapi-release/
pscp automasapi-v1.0.2-build.3.tar.gz.asc root@PBX_HOST:/root/automasapi-release/
```

Use Pageant for SSH keys. Do not embed tokens in saved sessions or scripts committed to git.

### Option C — download on the PBX with curl

```bash
curl -fsSL -H "Authorization: Bearer $GITHUB_TOKEN" \
  -H "Accept: application/octet-stream" \
  -o automasapi-v1.0.2-build.3.tar.gz \
  "https://api.github.com/repos/OWNER/REPO/releases/assets/ASSET_ID"
```

## Verify package integrity and signatures

On the PBX (or workstation), beside the artifacts:

```bash
# Extract verify helper from the tarball after a checksum-only check, or ship verify-release.sh with the assets.
sha256sum -c automasapi-v1.0.2-build.3.tar.gz.sha256

tar -tzf automasapi-v1.0.2-build.3.tar.gz | head
tar -xzf automasapi-v1.0.2-build.3.tar.gz
cd automasapi-v1.0.2-build.3
bash verify-release.sh ../automasapi-v1.0.2-build.3.tar.gz
# Require signature when .asc + public key are available:
bash verify-release.sh --require-signature --key keys/automasapi-release-public.asc \
  ../automasapi-v1.0.2-build.3.tar.gz
```

## Fresh installation

```bash
cd automasapi-v1.0.2-build.3
sudo bash install.sh
sudo automasapi-ctl health
```

The installer generates missing secrets, runs health checks, then enables the public API. Log rotation, Fail2ban, and additive firewall allows are configured automatically. Trusted IPs and HTTPS can be set during install or later with `automasapi-ctl`. Disruptive firewall policy changes still require `firewall.approved`.

AMI uses existing Issabel `admin` + `amiadminpwd`. See `docs/INSTALL.md`.

## Updating existing installations

```bash
cd automasapi-v1.0.2-build.3   # newly extracted package
sudo bash update.sh
# or: sudo automasapi-ctl update --package /path/to/automasapi-v1.0.2-build.3
sudo automasapi-ctl health
```

Updates from previous RC packages preserve `/etc/automasapi/automasapi.conf` (credentials, JWT, IP allowlist, CDR repair), Issabel AMI credentials, API database grants, and PBX dialplan data. Missing CDR keys are appended only when absent. The installer provisions the dedicated CDR maintenance account and approval secret when those values are still empty or placeholders, and never overwrites existing secrets. Application code under `/opt/automasapi` and the public entry are replaced from the package. After a successful update, downloaded archives, extracted packages, unused Automas theme overlays, and excess backups are removed automatically.

## Rollback

```bash
sudo automasapi-ctl rollback --list
sudo automasapi-ctl rollback --latest --confirm
# or restore a specific backup directory:
sudo bash /usr/local/share/automasapi/rollback.sh \
  --backup /var/lib/automasapi/backups/update-YYYYMMDDHHMMSS --confirm
```

Config restore requires an explicit `--restore-config`. Legacy `/pbxapi` HTTP access is never re-enabled automatically.
