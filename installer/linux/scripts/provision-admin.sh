#!/bin/bash
# Idempotently register the bootstrap system administrator and save the login
# information in a root-only file inside the instance data directory.
set -euo pipefail

API_BASE=""
UI_URL=""
EMAIL="admin@weknora.local"
USERNAME="admin"
PASSWORD=""
OUT=""

usage() {
  cat <<'EOF'
Usage: provision-admin.sh --api-url http://127.0.0.1:PORT --ui-url http://... \
                         --out /path/admin-login.txt [--email EMAIL] [--password PW]
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --api-url) API_BASE=${2:-}; shift 2 ;;
    --ui-url) UI_URL=${2:-}; shift 2 ;;
    --out) OUT=${2:-}; shift 2 ;;
    --email) EMAIL=${2:-}; shift 2 ;;
    --username) USERNAME=${2:-}; shift 2 ;;
    --password) PASSWORD=${2:-}; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 64 ;;
  esac
done

[ -n "$API_BASE" ] || { echo "missing --api-url" >&2; exit 64; }
[ -n "$OUT" ] || { echo "missing --out" >&2; exit 64; }
for cmd in curl sed grep; do command -v "$cmd" >/dev/null 2>&1 || { echo "missing required command: $cmd" >&2; exit 69; }; done

# Already provisioned: keep the existing password so the installer can be re-run.
if [ -s "$OUT" ]; then
  echo "admin credentials already present: $OUT"
  exit 0
fi

rand_hex() {
  local bytes="$1"
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "$bytes"
  else
    od -An -N"$bytes" -tx1 /dev/urandom | tr -d ' \n'
  fi
}

if [ -z "$PASSWORD" ]; then
  PASSWORD="Wk$(rand_hex 12)9"
fi

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
code=$(curl -sS -o "$tmp" -w '%{http_code}' -X POST \
  -H 'Content-Type: application/json' \
  --data "$(printf '{"username":"%s","email":"%s","password":"%s"}' "$USERNAME" "$EMAIL" "$PASSWORD")" \
  "${API_BASE%/}/api/v1/auth/register") || code=000

if [ "$code" != "200" ] && [ "$code" != "201" ]; then
  echo "admin registration failed (HTTP $code): $(head -c 500 "$tmp")" >&2
  exit 2
fi

umask 077
{
  echo "WeKnora system administrator"
  echo "UI: ${UI_URL}"
  echo "API: ${API_BASE%/}/api/v1"
  echo "Username: $USERNAME"
  echo "Email: $EMAIL"
  echo "Password: $PASSWORD"
  echo
  echo "First login: register/login page -> sign in with this email and password."
  echo "Change the password after the first login."
} > "$OUT"
chmod 0600 "$OUT"
echo "system administrator created; credentials: $OUT"
