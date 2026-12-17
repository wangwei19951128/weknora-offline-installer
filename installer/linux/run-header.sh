#!/bin/sh
# WeKnora Linux offline installer (self-extracting).
# The payload below this header is a gzip-compressed tar archive. It is
# extracted into a temporary directory owned by root, then install.sh runs.
set -eu

case "${1:-}" in
  -h|--help)
    cat <<'EOF'
WeKnora Linux shared installer (offline package, root required)

Usage: WeKnora-Linux-<arch>-v0.9.1-offline.run [options]

  --data-dir <absolute path>   Shared service data root (default /srv/weknora)
  --bind-address <ip>          Address for published UI/API ports (default 127.0.0.1;
                               use 0.0.0.0 to allow access from other machines)
  --http-port <port>           Host port for the API (default: first free >= 18080)
  --ui-port <port>             Host port for the Web UI (default: first free >= 18081)
  --public-url <url>           URL users use for the Web UI (invite links)
  --help                       Show this help
EOF
    exit 0
    ;;
esac

SELF=$0
case "$SELF" in
  /*) ;;
  *) SELF=$(pwd)/$SELF ;;
esac
[ -f "$SELF" ] || { echo "cannot locate package file: $SELF" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || { echo "This installer must be run as root." >&2; exit 1; }

LINE=$(awk '/^__WEKNORA_PAYLOAD__$/ { print NR + 1; exit }' "$SELF")
[ -n "$LINE" ] || { echo "package is corrupt: payload marker not found" >&2; exit 1; }

STAGE=/opt/.weknora-install.$$
cleanup() { rm -rf "$STAGE"; }
trap cleanup EXIT INT TERM HUP
mkdir -p "$STAGE" || { echo "cannot create $STAGE (disk full?)" >&2; exit 1; }

echo "[WeKnora] extracting payload to $STAGE ..."
if ! tail -n +"$LINE" "$SELF" | tar -xzf - -C "$STAGE"; then
  echo "[WeKnora] payload extraction failed (disk full or corrupt package)" >&2
  exit 1
fi
exec_mode=0
[ -f "$STAGE/install.sh" ] || { echo "package is corrupt: install.sh missing" >&2; exit 1; }
chmod +x "$STAGE/install.sh" 2>/dev/null || true
/bin/bash "$STAGE/install.sh" "$@"
exit $?
__WEKNORA_PAYLOAD__
