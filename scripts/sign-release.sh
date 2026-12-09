#!/usr/bin/env bash
# Sign an Automas API release archive with a detached GPG signature.
# Never commits or embeds private keys.
#
# Usage:
#   bash scripts/sign-release.sh dist/automasapi-vX.Y.Z.tar.gz
#   AUTOMASAPI_GPG_KEY_ID=0xABC... bash scripts/sign-release.sh dist/automasapi-vX.Y.Z.tar.gz
#
# Environment:
#   AUTOMASAPI_GPG_KEY_ID            Key ID / fingerprint / email
#   AUTOMASAPI_GPG_HOME              Optional GNUPGHOME override
#   AUTOMASAPI_GPG_PASSPHRASE_FILE   Optional passphrase file for batch CI (mode 0600)
set -euo pipefail

ARCHIVE="${1:-}"
if [[ -z "$ARCHIVE" || ! -f "$ARCHIVE" ]]; then
  echo "usage: bash scripts/sign-release.sh path/to/automasapi-vX.Y.Z.tar.gz" >&2
  exit 2
fi

command -v gpg >/dev/null 2>&1 || { echo "ERROR: gpg not found" >&2; exit 1; }

ARCHIVE="$(cd "$(dirname "$ARCHIVE")" && pwd)/$(basename "$ARCHIVE")"
SIG="${ARCHIVE}.asc"
CHECKSUM="${ARCHIVE}.sha256"

if [[ -n "${AUTOMASAPI_GPG_HOME:-}" ]]; then
  export GNUPGHOME="$AUTOMASAPI_GPG_HOME"
fi

KEY_ARGS=()
if [[ -n "${AUTOMASAPI_GPG_KEY_ID:-}" ]]; then
  KEY_ARGS+=(--local-user "$AUTOMASAPI_GPG_KEY_ID")
fi

PASS_ARGS=()
if [[ -n "${AUTOMASAPI_GPG_PASSPHRASE_FILE:-}" ]]; then
  [[ -f "$AUTOMASAPI_GPG_PASSPHRASE_FILE" ]] || { echo "ERROR: passphrase file missing" >&2; exit 1; }
  PASS_ARGS+=(--batch --yes --pinentry-mode loopback --passphrase-file "$AUTOMASAPI_GPG_PASSPHRASE_FILE")
fi

if [[ ! -f "$CHECKSUM" ]]; then
  (
    cd "$(dirname "$ARCHIVE")"
    if command -v sha256sum >/dev/null 2>&1; then
      sha256sum "$(basename "$ARCHIVE")" >"$(basename "$CHECKSUM")"
    else
      shasum -a 256 "$(basename "$ARCHIVE")" >"$(basename "$CHECKSUM")"
    fi
  )
  echo "created checksum: $CHECKSUM"
fi

rm -f "$SIG"
gpg "${PASS_ARGS[@]}" --armor --detach-sign "${KEY_ARGS[@]}" --output "$SIG" "$ARCHIVE"

echo "PASS: signed"
echo "  archive:   $ARCHIVE"
echo "  checksum:  $CHECKSUM"
echo "  signature: $SIG"
gpg --verify "$SIG" "$ARCHIVE"
echo
echo "Publish ${SIG} with the release. Never publish private keys."
echo "Customer verify: bash verify-release.sh $(basename "$ARCHIVE")"
