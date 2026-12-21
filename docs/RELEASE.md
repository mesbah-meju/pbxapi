# Automas API — Release Process

## Versioning

- File: `VERSION` (single line, no `v` prefix)
- File: `BUILD` (corrected rebuild number for the same application version)
- Git tags: `v` + VERSION + `-build.` + BUILD (example: `v1.0.2-build.3`)
- Archive name: `automasapi-v1.0.2-build.3.tar.gz`
- Changelog: `CHANGELOG.md`

Current stable release: **1.0.2 build 3**  
Original 1.0.2 archive: **v1.0.2** (preserved)  
Previous corrected archive: **v1.0.2-build.2** (preserved)  
Previous release: **1.0.1**

## Maintainer checklist

1. Update `VERSION`, `CHANGELOG.md`, and release notes as needed.
2. `bash scripts/validate-manifest.sh`
3. `bash scripts/build-release.sh --version $(tr -d '[:space:]' < VERSION)`
4. Optional: `AUTOMASAPI_GPG_KEY_ID=… bash scripts/sign-release.sh dist/automasapi-v….tar.gz`
5. Tag and push to trigger GitHub Actions, or attach `dist/*` assets manually to a GitHub Release.

## Artifacts

| File | Purpose |
|------|---------|
| `automasapi-vVERSION.tar.gz` | Installable package |
| `automasapi-vVERSION.tar.gz.sha256` | SHA-256 of the archive |
| `automasapi-vVERSION.tar.gz.asc` | Detached GPG signature (optional) |
| `automasapi-vVERSION-INSTALL.txt` | Short install instructions |
| `automasapi-vVERSION-RELEASE_INFO.txt` | Build metadata |

## Package integrity

- Build refuses live `config/automasapi.conf`, `.env`, private keys, and denied paths.
- The Fail2ban filter `config/fail2ban/filter.d/automasapi.conf` is packaged with the release.
- Manifest `install_copy` / `package_files` coverage is validated before archive creation and again against the staged files.
- Text files are stored with LF line endings. The archive embeds `checksums.sha256` generated from those Linux release files; `install.sh` verifies when digest lines are present.

## Signing policy

- Private keys stay in CI secrets or an offline signing host.
- Public key may ship as `keys/automasapi-release-public.asc`.
- Operators verify with `bash verify-release.sh [--require-signature] ARCHIVE`.

## Customer entry points (inside the package)

```bash
sudo bash install.sh     # fresh; enables the public API automatically
sudo bash update.sh      # existing
sudo automasapi-ctl …    # version|status|health|update|rollback|trusted-ip|https|security|firewall|theme
bash verify-release.sh   # integrity
```

Maintainer-only tooling under `scripts/` is **not** shipped in production archives.
