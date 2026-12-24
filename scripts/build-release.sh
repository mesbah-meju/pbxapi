#!/usr/bin/env bash
# Build a distributable Automas API release archive.
# Usage: bash scripts/build-release.sh [--version VERSION]
# Output under dist/: automasapi-vVERSION.tar.gz + .sha256 + INSTALL/RELEASE companions
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="${ROOT}/manifest.json"
VERSION_FILE="${ROOT}/VERSION"
OUT_DIR="${ROOT}/dist"

VERSION_OVERRIDE=""
BUILD_OVERRIDE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) VERSION_OVERRIDE="${2:-}"; shift 2 ;;
    --build) BUILD_OVERRIDE="${2:-}"; shift 2 ;;
    -h|--help)
      echo "Usage: bash scripts/build-release.sh [--version VERSION] [--build BUILD]"
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

if [[ -n "$VERSION_OVERRIDE" ]]; then
  VERSION="$VERSION_OVERRIDE"
else
  VERSION="$(tr -d '[:space:]' <"$VERSION_FILE")"
fi
[[ -n "$VERSION" ]] || { echo "ERROR: empty VERSION" >&2; exit 1; }

if [[ -n "$BUILD_OVERRIDE" ]]; then
  BUILD="$BUILD_OVERRIDE"
elif [[ -f "${ROOT}/BUILD" ]]; then
  BUILD="$(tr -d '[:space:]' <"${ROOT}/BUILD")"
else
  BUILD="1"
fi
[[ "$BUILD" =~ ^[0-9]+$ ]] || { echo "ERROR: invalid BUILD" >&2; exit 1; }

ARCHIVE_VER="$VERSION"
[[ "$ARCHIVE_VER" == v* ]] || ARCHIVE_VER="v${ARCHIVE_VER}"
NAME="automasapi-${ARCHIVE_VER}"
STAGE="${OUT_DIR}/.stage-${NAME}"
ARCHIVE="${OUT_DIR}/${NAME}.tar.gz"
CHECKSUM="${OUT_DIR}/${NAME}.tar.gz.sha256"

command -v php >/dev/null || { echo "ERROR: php required" >&2; exit 1; }
command -v tar >/dev/null || { echo "ERROR: tar required" >&2; exit 1; }
command -v sha256sum >/dev/null || command -v shasum >/dev/null \
  || { echo "ERROR: sha256sum or shasum required" >&2; exit 1; }

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$@"
  else
    shasum -a 256 "$@"
  fi
}

echo "== Automas API release build =="
echo "  root:    $ROOT"
echo "  version: $VERSION"
echo "  archive: $ARCHIVE"

echo "-- manifest validate --"
VALIDATE_OUT="$(bash "${ROOT}/scripts/validate-manifest.sh" "$ROOT")"
printf '%s\n' "$VALIDATE_OUT"
printf '%s\n' "$VALIDATE_OUT" | grep -q '^MANIFEST_OK' \
  || { echo "ERROR: manifest validation failed" >&2; exit 1; }

# Refuse shipping secrets / live data
for bad in \
  "${ROOT}/config/automasapi.conf" \
  "${ROOT}/.env" \
  "${ROOT}/key.pepper"
do
  if [[ -e "$bad" ]]; then
    echo "ERROR: refusing to package secret/live file: $bad" >&2
    exit 1
  fi
done

if find "$ROOT" -type f \( -name '*private*' -o -name 'secring.*' -o -name '*.gpg-passphrase' \) \
    ! -path '*/.git/*' 2>/dev/null | grep -q .; then
  echo "ERROR: refusing to package private key material" >&2
  exit 1
fi

rm -rf "$STAGE"
mkdir -p "$STAGE/$NAME" "$OUT_DIR"

# Production allowlist — never copy whole repo
PRODUCTION_ROOT_FILES=(
  VERSION
  BUILD
  CHANGELOG.md
  manifest.json
  README.md
  install.sh
  install-lib.sh
  install-security.sh
  install-ops.sh
  install-hardening.sh
  update.sh
  upgrade.sh
  uninstall.sh
  rollback.sh
  verify-release.sh
  bootstrap.php
  index.php
  readme.php
)

PRODUCTION_OPTIONAL_ROOT=(
  Parsedown.php
)

PRODUCTION_DIRS=(
  lib
  models
  controllers
  public
  config
  bin
  docs
  migrations
  themes
)

PRODUCTION_DOC_ALLOW=(
  docs/INSTALL.md
  docs/COMPATIBILITY.md
  docs/CDR_REPAIR.md
  docs/DISTRIBUTION.md
  docs/RELEASE.md
)

PRODUCTION_DENY_REGEX='(^|/)(\.git|\.github|\.cursor|dist/|scripts/|agent-transcripts|SECURITY_HARDENING|AUTOMAS_FINAL|EXCLUSIONS|\.gitignore|keys/.*private)($|/)'

copy_file() {
  local rel="$1"
  local src="${ROOT}/${rel}"
  local dst="${STAGE}/${NAME}/${rel}"
  [[ -f "$src" ]] || { echo "ERROR: missing required file: $rel" >&2; exit 1; }
  mkdir -p "$(dirname "$dst")"
  cp -a "$src" "$dst"
}

copy_dir_filtered() {
  local rel="$1"
  local src="${ROOT}/${rel}"
  local dst="${STAGE}/${NAME}/${rel}"
  local exclude_live=()
  [[ -d "$src" ]] || { echo "ERROR: missing required directory: $rel" >&2; exit 1; }
  mkdir -p "$dst"
  # Exclude only the live generated config. The Fail2ban filter is also named
  # automasapi.conf and must ship with the release.
  if [[ "$rel" == "config" ]]; then
    exclude_live+=(--exclude='./automasapi.conf')
  fi
  tar -C "$src" \
    --exclude='.git' \
    --exclude='*.log' \
    --exclude='*.bak' \
    --exclude='*.sqlite' \
    --exclude='.env' \
    --exclude='desktop.ini' \
    --exclude='Thumbs.db' \
    --exclude='*.psd' \
    "${exclude_live[@]}" \
    -cf - . | tar -C "$dst" -xf -
}

is_text_file() {
  local file="$1"
  [[ -s "$file" ]] || return 0
  grep -Iq . "$file" 2>/dev/null
}

normalize_stage_lf() {
  local f tmp
  while IFS= read -r -d '' f; do
    is_text_file "$f" || continue
    if grep -q $'\r' "$f" 2>/dev/null; then
      tmp="${f}.lf"
      tr -d '\r' <"$f" >"$tmp"
      mv -f "$tmp" "$f"
    fi
  done < <(find "${STAGE}/${NAME}" -type f -print0)
}

verify_staged_manifest_files() {
  php -r '
    $stage = rtrim($argv[1], "/\\");
    $manifestPath = $argv[2];
    $m = json_decode(file_get_contents($manifestPath), true);
    if (!is_array($m)) {
      fwrite(STDERR, "ERROR: invalid JSON in manifest.json\n");
      exit(1);
    }
    $missing = array();
    $pkg = isset($m["package_files"]) && is_array($m["package_files"]) ? $m["package_files"] : array();
    foreach ($pkg as $rel) {
      $rel = str_replace("\\", "/", (string)$rel);
      $path = $stage . "/" . rtrim($rel, "/");
      $wantDir = (substr($rel, -1) === "/") || is_dir($path);
      if ($wantDir) {
        if (!is_dir($path)) {
          $missing[] = $rel;
          continue;
        }
        $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($path, FilesystemIterator::SKIP_DOTS));
        $count = 0;
        foreach ($it as $file) {
          if ($file->isFile()) { $count++; }
        }
        if ($count === 0) {
          $missing[] = $rel . " (empty directory)";
        }
      } elseif (!is_file($path)) {
        $missing[] = $rel;
      }
    }
    foreach (($m["install_copy"] ?? array()) as $entry) {
      if (empty($entry["src"]) || !empty($entry["optional"])) {
        continue;
      }
      $src = rtrim(str_replace("\\", "/", $entry["src"]), "/");
      $path = $stage . "/" . $src;
      if (!is_file($path) && !is_dir($path)) {
        $missing[] = $entry["src"] . " (install_copy)";
      }
    }
    $required = array(
      "config/fail2ban/filter.d/automasapi.conf",
      "config/fail2ban/jail.d/automasapi.local",
      "checksums.sha256"
    );
    foreach ($required as $rel) {
      if ($rel === "checksums.sha256") {
        continue;
      }
      if (!is_file($stage . "/" . $rel)) {
        $missing[] = $rel;
      }
    }
    if (is_file($stage . "/config/automasapi.conf") || is_file($stage . "/.env")) {
      fwrite(STDERR, "ERROR: live credentials present in release stage\n");
      exit(1);
    }
    if ($missing) {
      fwrite(STDERR, "ERROR: release stage missing required files:\n  - " . implode("\n  - ", array_unique($missing)) . "\n");
      exit(1);
    }
    echo "STAGE_OK\n";
  ' "${STAGE}/${NAME}" "$MANIFEST"
}

echo "-- copy production files --"
for rel in "${PRODUCTION_ROOT_FILES[@]}"; do
  copy_file "$rel"
done
for rel in "${PRODUCTION_OPTIONAL_ROOT[@]}"; do
  [[ -f "${ROOT}/${rel}" ]] && copy_file "$rel"
done
for rel in "${PRODUCTION_DIRS[@]}"; do
  copy_dir_filtered "$rel"
done

# Keep only allowed docs (remove any accidental extras under docs/)
find "${STAGE}/${NAME}/docs" -type f 2>/dev/null | while read -r f; do
  rel="${f#${STAGE}/${NAME}/}"
  keep=0
  for allow in "${PRODUCTION_DOC_ALLOW[@]}"; do
    [[ "$rel" == "$allow" ]] && keep=1 && break
  done
  [[ "$keep" -eq 1 ]] || rm -f "$f"
done

# Optional public signing key
if [[ -f "${ROOT}/keys/automasapi-release-public.asc" ]]; then
  mkdir -p "${STAGE}/${NAME}/keys"
  cp -a "${ROOT}/keys/automasapi-release-public.asc" "${STAGE}/${NAME}/keys/automasapi-release-public.asc"
fi

# Enforce VERSION and BUILD inside archive
printf '%s\n' "$VERSION" >"${STAGE}/${NAME}/VERSION"
printf '%s\n' "$BUILD" >"${STAGE}/${NAME}/BUILD"

# Strip denied / secret patterns from stage
while IFS= read -r -d '' f; do
  rel="${f#${STAGE}/${NAME}/}"
  if [[ "$rel" =~ $PRODUCTION_DENY_REGEX ]]; then
    echo "ERROR: denied path present in stage: $rel" >&2
    exit 1
  fi
done < <(find "${STAGE}/${NAME}" -type f -print0)

find "${STAGE}/${NAME}" -type f \( \
  -name '*.sqlite' -o -name '*.sqlite-*' -o -name 'key.pepper' \
  -o -name '*.log' -o -name '*.bak' -o -name '.env' \
  -o -name '*private*' -o -name 'secring.*' \
\) -print -delete 2>/dev/null || true

rm -f "${STAGE}/${NAME}/config/automasapi.conf" 2>/dev/null || true
[[ -f "${STAGE}/${NAME}/config/fail2ban/filter.d/automasapi.conf" ]] \
  || { echo "ERROR: release is missing config/fail2ban/filter.d/automasapi.conf" >&2; exit 1; }

echo "-- normalize LF line endings --"
normalize_stage_lf

# Generate package-internal checksums from the staged Linux release files.
# Do not pipe a shell function through xargs (not an external command).
(
  cd "${STAGE}/${NAME}"
  : >checksums.sha256
  while IFS= read -r -d '' rel; do
    [[ "$rel" == "./checksums.sha256" ]] && continue
    sha256_file "$rel" >>checksums.sha256
  done < <(find . -type f ! -name 'checksums.sha256' -print0 | LC_ALL=C sort -z)
)

echo "-- verify staged manifest files --"
verify_staged_manifest_files
[[ -f "${STAGE}/${NAME}/checksums.sha256" ]] \
  || { echo "ERROR: staged checksums.sha256 missing" >&2; exit 1; }

cat >"${STAGE}/${NAME}/RELEASE_INFO.txt" <<EOF
Automas API release
===================
Product:     Automas API
Vendor:      Automas Technologies
Version:     ${VERSION}
Build:       ${BUILD}
Archive:     ${NAME}.tar.gz
Built_at:    $(date -u +%Y-%m-%dT%H:%M:%SZ)
Host:        $(hostname 2>/dev/null || echo unknown)
PHP_target:  7.4
Platform:    Issabel 5 / Rocky Linux 8 / Apache / Asterisk / MariaDB

Contents:
  - Application sources (manifest-based install map)
  - CHANGELOG.md
  - install.sh (fresh install)
  - update.sh (existing installation update)
  - rollback.sh
  - verify-release.sh
  - bin/automasapi-ctl
  - Optional Automas Issabel theme sources under themes/automas_issabel
  - Essential docs (INSTALL, COMPATIBILITY, CDR_REPAIR, DISTRIBUTION, RELEASE)
  - CDR contract v4 retrieval, authenticated schema repair, and maintenance provisioning
  - Audit remediation: advisory patching, ModSecurity DetectionOnly, web headers, auditd, auth audit

Excluded (never ship):
  - Live automasapi.conf / .env / credentials
  - Runtime data, logs, backups, rate-limit state
  - Development reports, local archives, and maintainer build tooling under scripts/
  - .git / .github
  - Private signing keys
EOF

cat >"${STAGE}/${NAME}/INSTALL.txt" <<EOF
Automas API ${VERSION} — installation
=====================================

1) Transfer this archive (and .sha256 / .asc) to the PBX. Git is not required on the host.

2) Verify:
     bash verify-release.sh ${NAME}.tar.gz
     # or: bash verify-release.sh --require-signature ${NAME}.tar.gz

3) Extract:
     tar -xzf ${NAME}.tar.gz
     cd ${NAME}

4) Fresh install:
     sudo bash install.sh

5) Update an existing installation (preserves config / AMI / DB / IP allowlist):
     sudo bash update.sh

Management:
     sudo automasapi-ctl version|status|health|update|rollback
     sudo automasapi-ctl trusted-ip|https|security|firewall
     sudo automasapi-ctl theme install|update|status|restore|cleanup
     sudo automasapi-ctl security advisories|patch|hardening|allow|audit

Docs: docs/INSTALL.md, docs/DISTRIBUTION.md, docs/RELEASE.md
EOF

echo "-- create archive --"
# Root-owned, not group/world writable: the installer runs these files as root.
tar -C "$STAGE" --owner=0 --group=0 --numeric-owner --mode='go-w' -czf "$ARCHIVE" "$NAME"
(
  cd "$OUT_DIR"
  sha256_file "$(basename "$ARCHIVE")" >"$(basename "$CHECKSUM")"
)

cp -f "${STAGE}/${NAME}/INSTALL.txt" "${OUT_DIR}/${NAME}-INSTALL.txt"
cp -f "${STAGE}/${NAME}/RELEASE_INFO.txt" "${OUT_DIR}/${NAME}-RELEASE_INFO.txt"
cp -f "${STAGE}/${NAME}/checksums.sha256" "${OUT_DIR}/${NAME}-checksums.sha256" || true

rm -rf "$STAGE"

echo
echo "PASS: release artifacts"
echo "  $ARCHIVE"
echo "  $CHECKSUM"
echo "  ${OUT_DIR}/${NAME}-INSTALL.txt"
echo "  ${OUT_DIR}/${NAME}-RELEASE_INFO.txt"
sha256_file "$ARCHIVE"
echo
echo "Optional signing:"
echo "  AUTOMASAPI_GPG_KEY_ID=… bash scripts/sign-release.sh $ARCHIVE"
