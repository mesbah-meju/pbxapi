#!/usr/bin/env bash
# Verify Automas API release archive integrity (SHA-256) and optional GPG authenticity.
#
# Usage:
#   bash verify-release.sh automasapi-vX.Y.Z.tar.gz
#   bash verify-release.sh --require-signature [--key public.asc] automasapi-vX.Y.Z.tar.gz
set -euo pipefail

REQUIRE_SIG=0
KEY_FILE="${AUTOMASAPI_RELEASE_PUBLIC_KEY:-}"
ARCHIVE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --require-signature) REQUIRE_SIG=1; shift ;;
    --key) KEY_FILE="${2:-}"; shift 2 ;;
    -h|--help)
      cat <<'EOF'
Usage: bash verify-release.sh [--require-signature] [--key public.asc] ARCHIVE.tar.gz

Verifies SHA-256 checksum (required) and detached GPG signature when present.
EOF
      exit 0
      ;;
    -*)
      echo "unknown option: $1" >&2
      exit 2
      ;;
    *)
      if [[ -n "$ARCHIVE" ]]; then
        KEY_FILE="$1"
      else
        ARCHIVE="$1"
      fi
      shift
      ;;
  esac
done

if [[ -z "$ARCHIVE" || ! -f "$ARCHIVE" ]]; then
  echo "usage: bash verify-release.sh [--require-signature] [--key public.asc] ARCHIVE.tar.gz" >&2
  exit 2
fi

ARCHIVE="$(cd "$(dirname "$ARCHIVE")" && pwd)/$(basename "$ARCHIVE")"
DIR="$(dirname "$ARCHIVE")"
BASE="$(basename "$ARCHIVE")"
CHECKSUM="${ARCHIVE}.sha256"
SIG="${ARCHIVE}.asc"

echo "== Automas API release verification =="
echo "archive: $ARCHIVE"

if [[ ! -f "$CHECKSUM" ]]; then
  echo "FAIL: missing checksum file $CHECKSUM"
  exit 1
fi

(
  cd "$DIR"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum -c "$BASE.sha256"
  else
    shasum -a 256 -c "$BASE.sha256"
  fi
) && echo "PASS: sha256" || { echo "FAIL: sha256 mismatch"; exit 1; }

if [[ -z "$KEY_FILE" ]]; then
  for cand in \
    "${DIR}/automasapi-release-public.asc" \
    "${DIR}/keys/automasapi-release-public.asc" \
    "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/keys/automasapi-release-public.asc"
  do
    if [[ -f "$cand" ]]; then
      KEY_FILE="$cand"
      break
    fi
  done
fi

if [[ ! -f "$SIG" ]]; then
  if [[ "$REQUIRE_SIG" -eq 1 ]]; then
    echo "FAIL: missing detached signature $SIG (--require-signature)"
    exit 1
  fi
  echo "INFO: no .asc signature present — checksum-only verification"
  echo "PASS: verify-release (checksum)"
  exit 0
fi

command -v gpg >/dev/null 2>&1 || { echo "FAIL: gpg required to verify signature $SIG"; exit 1; }

TMP_GNUPG="$(mktemp -d)"
cleanup() { rm -rf "$TMP_GNUPG"; }
trap cleanup EXIT
export GNUPGHOME="$TMP_GNUPG"
chmod 700 "$TMP_GNUPG"

if [[ -z "$KEY_FILE" || ! -f "$KEY_FILE" ]]; then
  if [[ "$REQUIRE_SIG" -eq 1 ]]; then
    echo "FAIL: --require-signature needs a trusted public key (--key / AUTOMASAPI_RELEASE_PUBLIC_KEY / keys/automasapi-release-public.asc)"
    exit 1
  fi
  echo "WARN: no Automas API public key file found; verifying against current trustdb only"
else
  gpg --batch --import "$KEY_FILE" >/dev/null 2>&1 \
    || { echo "FAIL: could not import public key $KEY_FILE"; exit 1; }
  echo "INFO: imported public key from $KEY_FILE"
fi

STATUS="$(mktemp)"
set +e
gpg --status-file "$STATUS" --verify "$SIG" "$ARCHIVE" 2>/dev/null
grc=$?
set -e

if [[ "$grc" -ne 0 ]] || ! grep -q '^\[GNUPG:\] GOODSIG ' "$STATUS"; then
  echo "FAIL: GPG signature verification failed"
  [[ -f "$STATUS" ]] && grep '^\[GNUPG:\]' "$STATUS" || true
  rm -f "$STATUS"
  exit 1
fi

GOOD="$(grep '^\[GNUPG:\] GOODSIG ' "$STATUS" | head -1)"
VALID="$(grep '^\[GNUPG:\] VALIDSIG ' "$STATUS" | head -1 || true)"
echo "PASS: gpg signature ($GOOD)"
[[ -n "$VALID" ]] && echo "INFO: $VALID"
rm -f "$STATUS"

echo "PASS: verify-release (checksum + signature)"
exit 0
