#!/bin/bash
# WeKnora shared Linux (rootful Docker) installer.
#
# This script is run from the extracted payload of the self-extracting .run
# package. It installs a dedicated Docker daemon, the offline images, a shared
# standard-edition WeKnora stack and systemd units. Service data lives in the
# administrator-selected data directory; program/image state is local and
# rebuildable.
set -euo pipefail

PAYLOAD_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PREFIX=/opt/weknora
ETC=/etc/weknora
STATE_DIR=/var/lib/weknora
ENGINE_DIR=/var/lib/weknora/engine
RUN_DIR=/run/weknora
INSTANCE_FILE=/etc/weknora/instance.env
SERVICE_USER=root
DATA_DIR=""
BIND_ADDRESS=""
APP_PORT=""
FRONTEND_PORT=""
PUBLIC_URL=""
DEFAULT_DATA_DIR=/srv/weknora
CGROUP_DRIVER=systemd

log() { printf '[WeKnora] %s\n' "$*"; }
warn() { printf '[WeKnora] WARNING: %s\n' "$*" >&2; }
die() { printf '[WeKnora] ERROR: %s\n' "$*" >&2; exit 1; }

# Kylin V10 exposes KYSEC differently across SP levels:
#   SP1:  "KySec status: enabled" / "exec control : enforcing"
#   newer: "Kysec status: enforcing" / "exectl : on"
# Treat exec control as enforcing when either form says so.
kysec_exec_enforcing() {
  local out
  if command -v getstatus >/dev/null 2>&1; then
    out=$(getstatus 2>/dev/null || true)
    if printf '%s\n' "$out" | grep -Eqi \
      'exec[[:space:]_-]*control[[:space:]]*:[[:space:]]*(enforcing|on)|exectl[[:space:]]*:[[:space:]]*(enforcing|on)|kysec status[[:space:]]*:[[:space:]]*enforcing'; then
      return 0
    fi
  fi
  if command -v kysecctl >/dev/null 2>&1; then
    out=$(kysecctl status 2>/dev/null || true)
    if printf '%s\n' "$out" | grep -Eqi \
      'exec[[:space:]_-]*control[[:space:]]*:[[:space:]]*(enforcing|on)|exectl[[:space:]]*:[[:space:]]*(enforcing|on)|kysec status[[:space:]]*:[[:space:]]*enforcing|mode[[:space:]]*:[[:space:]]*(normal|enforcing)'; then
      return 0
    fi
  fi
  return 1
}

# True when KYSEC status/management tooling is present. We also pre-mark files
# when exec control is currently soft/off, so enabling it later does not break
# the installed WeKnora service.
kysec_tools_present() {
  command -v getstatus >/dev/null 2>&1 ||
    command -v kysecctl >/dev/null 2>&1 ||
    command -v kysec_set >/dev/null 2>&1 ||
    { command -v setfattr >/dev/null 2>&1 && grep -qi 'kylin' /etc/os-release 2>/dev/null; }
}

# Mark only WeKnora-owned files as exec-trusted. This does not disable KYSEC
# globally. Prefer the Kylin tool; fall back to the per-file xattr used on
# Kylin V10 SP1.
kysec_trust_tree() {
  local path="$1"
  [ -e "$path" ] || return 0
  if command -v kysec_set >/dev/null 2>&1; then
    if kysec_set -n exectl -v trusted -r "$path" >/dev/null 2>&1; then
      return 0
    fi
  fi
  if command -v setfattr >/dev/null 2>&1; then
    if find "$path" -type f -exec setfattr -n security.kysec.exec -v allowed {} + >/dev/null 2>&1; then
      return 0
    fi
  fi
  return 1
}

usage() {
  cat <<'EOF'
WeKnora Linux shared installer (offline package, root required)

Usage: WeKnora-Linux-<arch>-v0.9.1-offline.run [options]

  --data-dir <absolute path>   Shared service data root (default /srv/weknora)
  --bind-address <ip>          Address for published UI/API ports (default 127.0.0.1;
                               use 0.0.0.0 to allow access from other machines)
  --http-port <port>           Host port for the API (default: first free >= 18080)
  --ui-port <port>             Host port for the Web UI (default: first free >= 18081)
  --public-url <url>           URL users use for the Web UI (invite links). Default
                               is derived from bind address and UI port.
  --help                       Show this help

The installer is idempotent: run the same or a newer package again to upgrade
programs and images while preserving the data directory, secrets and ports.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --data-dir) [ $# -ge 2 ] || die "--data-dir needs a value"; DATA_DIR=$2; shift 2 ;;
    --bind-address) [ $# -ge 2 ] || die "--bind-address needs a value"; BIND_ADDRESS=$2; shift 2 ;;
    --http-port) [ $# -ge 2 ] || die "--http-port needs a value"; APP_PORT=$2; shift 2 ;;
    --ui-port) [ $# -ge 2 ] || die "--ui-port needs a value"; FRONTEND_PORT=$2; shift 2 ;;
    --public-url) [ $# -ge 2 ] || die "--public-url needs a value"; PUBLIC_URL=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "must be run as root"
[ -f "$PAYLOAD_DIR/version" ] || die "payload is incomplete (missing version)"
VERSION=$(tr -d '[:space:]' < "$PAYLOAD_DIR/version")
PACKAGE_ARCH=$(tr -d '[:space:]' < "$PAYLOAD_DIR/arch" 2>/dev/null || true)
[ -n "$PACKAGE_ARCH" ] || die "payload is incomplete (missing arch)"
[ -d "$PAYLOAD_DIR/bin" ] || die "payload is incomplete (missing bin/)"
[ -d "$PAYLOAD_DIR/images" ] || die "payload is incomplete (missing images/)"
[ -f "$PAYLOAD_DIR/compose/docker-compose.yml" ] || die "payload is incomplete (missing compose file)"

# ---------------------------------------------------------------- preflight
[ -d /run/systemd/system ] || die "systemd is required (this installer manages the service with systemd)"
[ -x /usr/bin/systemctl ] || [ -x /bin/systemctl ] || die "systemctl is required"

arch=$(uname -m)
[ "$arch" = "arm64" ] && arch=aarch64
[ "$arch" = "$PACKAGE_ARCH" ] || die "this package is linux/$PACKAGE_ARCH; detected $arch"
kver=$(uname -r | sed 's/[-+].*$//')
if [ "$(printf '%s\n%s\n' '4.18' "$kver" | sort -V | head -n1)" != "4.18" ]; then
  die "kernel $kver is too old (need >= 4.18)"
fi

for cmd in tar gzip sha256sum awk sed grep modprobe iptables curl install stat df; do
  command -v "$cmd" >/dev/null 2>&1 || die "missing required host command: $cmd"
done

if [ -f /sys/fs/cgroup/cgroup.controllers ]; then
  CGROUP_DRIVER=systemd
else
  # Kylin V10 hosts with cgroup v1 use the cgroupfs driver, Docker's
  # native choice there and avoids relying on systemd's cgroup v1 delegation.
  CGROUP_DRIVER=cgroupfs
fi

distro=""
if [ -r /etc/os-release ]; then
  distro=$(awk -F= '/^PRETTY_NAME=/{gsub(/^"|"$/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || true)
fi
page_size=$(getconf PAGESIZE 2>/dev/null || true)
log "preflight: os=${distro:-unknown} architecture=$arch kernel=$kver pagesize=${page_size:-unknown} cgroup_driver=$CGROUP_DRIVER"

# Kylin V10 can enable KYSEC with execution control. Unsigned Docker and
# WeKnora binaries may then be rejected. Mark our own files below; never
# disable KYSEC globally from the installer.
if kysec_exec_enforcing; then
  if command -v kysec_set >/dev/null 2>&1 || command -v setfattr >/dev/null 2>&1; then
    log "preflight: KYSEC exec control is enforcing; WeKnora files will be marked exec-trusted"
  else
    warn "KYSEC exec control is enforcing, but neither kysec_set nor setfattr is available; add /opt/weknora to the KYSEC exec whitelist or adjust KYSEC according to site policy, then rerun"
  fi
elif kysec_tools_present; then
  if command -v kysec_set >/dev/null 2>&1 || command -v setfattr >/dev/null 2>&1; then
    log "preflight: KYSEC tools detected; WeKnora files will be pre-marked exec-trusted"
  else
    warn "KYSEC tools detected but neither kysec_set nor setfattr is available; if KYSEC exec control is enabled, add /opt/weknora to the KYSEC exec whitelist before starting the stack"
  fi
fi
if command -v getenforce >/dev/null 2>&1; then
  selinux=$(getenforce 2>/dev/null || true)
  if [ "$selinux" = "Enforcing" ]; then
    warn "SELinux is enforcing; container bind mounts may be denied. Verify the Docker/SELinux policy or adjust it according to site policy before starting the stack."
  fi
fi

bash "$PAYLOAD_DIR/scripts/prepare-docker.sh" || true

grep -qw overlay /proc/filesystems || die "overlay filesystem is not available; load the overlay module first"
iptables -t nat -L -n >/dev/null 2>&1 || die "iptables/NAT is not usable (load the iptables/nf_tables kernel modules and retry)"
log "preflight: overlay and iptables are usable"

port_in_use() {
  local hex
  hex=$(printf '%04X' "$1")
  awk -v p=":$hex" 'FNR > 1 && $4 == "0A" && substr($2, length($2)-length(p)+1) == p { found=1 } END { exit !found }' \
    /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

port_valid() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

find_free_port() {
  local p=$1
  while [ "$p" -le 65535 ]; do
    if ! port_in_use "$p"; then printf '%s\n' "$p"; return 0; fi
    p=$((p + 1))
  done
  return 1
}

validate_ipv4() {
  case "$1" in
    ''|*[!0-9.]*) return 1 ;;
  esac
  case "$1" in
    127.0.0.1|0.0.0.0) return 0 ;;
  esac
  return 1
}

safe_data_path() {
  local p=${1%/}
  [ -n "$p" ] || return 1
  case "$p" in
    /|/bin|/boot|/dev|/etc|/home|/lib*|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/var) return 1 ;;
    /*) ;;
    *) return 1 ;;
  esac
  case "$p" in
    *[[:space:]\$\`\#\"\']*) return 1 ;;
  esac
  return 0
}

# ---------------------------------------------------------------- existing instance
REINSTALL=0
USER_DATA_DIR=$DATA_DIR
USER_BIND=$BIND_ADDRESS
USER_APP_PORT=$APP_PORT
USER_FRONTEND_PORT=$FRONTEND_PORT
USER_PUBLIC_URL=$PUBLIC_URL
if [ -r "$INSTANCE_FILE" ]; then
  REINSTALL=1
  # shellcheck disable=SC1090
  . "$INSTANCE_FILE"
  [ -n "${WK_DATA_DIR:-}" ] || die "existing instance file has no WK_DATA_DIR"
  if [ -n "$USER_DATA_DIR" ] && [ "${USER_DATA_DIR%/}" != "$WK_DATA_DIR" ]; then
    die "existing installation uses data directory $WK_DATA_DIR; refusing to use $USER_DATA_DIR"
  fi
  if [ -n "$USER_BIND" ] && [ "$USER_BIND" != "$WK_BIND_ADDRESS" ]; then
    die "bind address changes require editing $INSTANCE_FILE and restarting the service"
  fi
  if [ -n "$USER_APP_PORT" ] && [ "$USER_APP_PORT" != "$WK_APP_PORT" ]; then
    die "API port changes require editing $INSTANCE_FILE and $DATA_DIR/config/weknora.env"
  fi
  if [ -n "$USER_FRONTEND_PORT" ] && [ "$USER_FRONTEND_PORT" != "$WK_FRONTEND_PORT" ]; then
    die "UI port changes require editing $INSTANCE_FILE and $DATA_DIR/config/weknora.env"
  fi
  if [ -n "$USER_PUBLIC_URL" ] && [ "$USER_PUBLIC_URL" != "${WK_UI_URL:-}" ]; then
    die "public URL changes require editing $DATA_DIR/config/weknora.env"
  fi
  DATA_DIR=$WK_DATA_DIR
  APP_PORT=$WK_APP_PORT
  FRONTEND_PORT=$WK_FRONTEND_PORT
  BIND_ADDRESS=$WK_BIND_ADDRESS
  PUBLIC_URL=${WK_UI_URL:-}
  log "existing instance detected: data=$DATA_DIR ports=$APP_PORT/$FRONTEND_PORT"
fi

# ---------------------------------------------------------------- choose data dir
if [ -z "$DATA_DIR" ]; then
  if [ -t 0 ]; then
    printf 'Data directory [%s]: ' "$DEFAULT_DATA_DIR"
    read -r answer || true
    DATA_DIR=${answer:-$DEFAULT_DATA_DIR}
  else
    DATA_DIR=$DEFAULT_DATA_DIR
  fi
fi
DATA_DIR=${DATA_DIR%/}
safe_data_path "$DATA_DIR" || die "unsafe or invalid data directory: '$DATA_DIR' (use an absolute path without spaces or shell metacharacters)"
case "$DATA_DIR" in
  /*) ;;
  *) die "data directory must be an absolute path" ;;
esac

mkdir -p "$DATA_DIR"
parent=$(dirname "$DATA_DIR")
fstype=$(stat -f -c %T "$parent" 2>/dev/null || echo unknown)
case "$fstype" in
  nfs*|cifs|smb*|sshfs|fuse.sshfs) die "data directory is on a network filesystem ($fstype); use local disk" ;;
esac

if [ "$REINSTALL" -eq 0 ]; then
  # Refuse to take over an unrelated non-empty directory.
  if [ -n "$(ls -A "$DATA_DIR" 2>/dev/null || true)" ]; then
    die "data directory is not empty: $DATA_DIR (choose an empty directory, or reuse an existing WeKnora instance)"
  fi
fi

free_kb=$(df -Pk "$DATA_DIR" | awk 'NR==2 {print $4}')
free_engine_kb=$(df -Pk "$(dirname "$STATE_DIR")" 2>/dev/null | awk 'NR==2 {print $4}' || echo 0)
if [ "${free_engine_kb:-0}" -lt 20000000 ] || [ "${free_kb:-0}" -lt 10000000 ]; then
  warn "low free space: data filesystem ${free_kb:-?} KB, engine filesystem ${free_engine_kb:-?} KB. At least 30 GB total is recommended."
fi

# ---------------------------------------------------------------- validate / choose ports
if [ -z "$BIND_ADDRESS" ]; then BIND_ADDRESS=127.0.0.1; fi
validate_ipv4 "$BIND_ADDRESS" || die "bind address must be 127.0.0.1 or 0.0.0.0"

if [ "$REINSTALL" -eq 1 ]; then
  port_valid "$APP_PORT" || die "invalid API port in existing instance"
  port_valid "$FRONTEND_PORT" || die "invalid UI port in existing instance"
elif [ -n "$APP_PORT" ]; then
  port_valid "$APP_PORT" || die "invalid --http-port"
  port_in_use "$APP_PORT" && die "API port $APP_PORT is already in use"
else
  APP_PORT=$(find_free_port 18080) || die "no free API port found"
fi
if [ "$REINSTALL" -eq 1 ]; then
  :
elif [ -n "$FRONTEND_PORT" ]; then
  port_valid "$FRONTEND_PORT" || die "invalid --ui-port"
  port_in_use "$FRONTEND_PORT" && die "UI port $FRONTEND_PORT is already in use"
else
  FRONTEND_PORT=$(find_free_port 18081) || die "no free UI port found"
fi
[ "$APP_PORT" != "$FRONTEND_PORT" ] || die "API and UI ports must differ"

if [ -z "$PUBLIC_URL" ]; then
  if [ "$BIND_ADDRESS" = "0.0.0.0" ]; then
    ip=$(hostname -I 2>/dev/null | awk '{print $1}')
    [ -n "$ip" ] || die "could not determine host IP; pass --public-url"
    PUBLIC_URL="http://$ip:$FRONTEND_PORT"
  elif [ "$BIND_ADDRESS" = "127.0.0.1" ]; then
    PUBLIC_URL="http://127.0.0.1:$FRONTEND_PORT"
  else
    PUBLIC_URL="http://$BIND_ADDRESS:$FRONTEND_PORT"
  fi
fi
case "$PUBLIC_URL" in
  http://*|https://*) ;;
  *) die "--public-url must start with http:// or https://" ;;
esac

# ---------------------------------------------------------------- verify payload
if [ -f "$PAYLOAD_DIR/SHA256SUMS" ]; then
  log "verifying payload checksums (images are large; this can take a minute)"
  if ! (cd "$PAYLOAD_DIR" && sha256sum -c SHA256SUMS --status); then
    (cd "$PAYLOAD_DIR" && sha256sum -c SHA256SUMS) >&2 || true
    die "payload checksum verification failed"
  fi
else
  warn "payload has no SHA256SUMS; relying on archive integrity only"
fi

# ---------------------------------------------------------------- stop existing stack before replacing programs
if [ "$REINSTALL" -eq 1 ]; then
  systemctl stop weknora.service 2>/dev/null || true
  systemctl stop weknora-host-bridge.service 2>/dev/null || true
fi

# ---------------------------------------------------------------- install programs
log "installing program files to $PREFIX"
install -d -m 0755 "$PREFIX" "$PREFIX/bin" "$PREFIX/compose" "$PREFIX/config" "$PREFIX/scripts" "$PREFIX/systemd" "$PREFIX/docs"
for f in "$PAYLOAD_DIR"/bin/*; do
  [ -f "$f" ] || continue
  install -m 0755 "$f" "$PREFIX/bin/$(basename "$f")"
done
install -m 0644 "$PAYLOAD_DIR/compose/docker-compose.yml" "$PREFIX/compose/docker-compose.yml"
[ -f "$PAYLOAD_DIR/config/config.yaml" ] && install -m 0644 "$PAYLOAD_DIR/config/config.yaml" "$PREFIX/config/config.yaml"
for f in "$PAYLOAD_DIR"/scripts/*; do
  [ -f "$f" ] || continue
  install -m 0755 "$f" "$PREFIX/scripts/$(basename "$f")"
done
for f in "$PAYLOAD_DIR"/systemd/*.service; do
  [ -f "$f" ] || continue
  install -m 0644 "$f" "/etc/systemd/system/$(basename "$f")"
done
if [ -d "$PAYLOAD_DIR/docs" ]; then
  cp -a "$PAYLOAD_DIR/docs/." "$PREFIX/docs/"
  chmod -R a+rX "$PREFIX/docs"
fi
printf '%s\n' "$VERSION" > "$PREFIX/VERSION"
ln -sf "$PREFIX/bin/weknora" /usr/local/bin/weknora

if kysec_tools_present; then
  log "KYSEC: marking $PREFIX as exec-trusted"
  if ! kysec_trust_tree "$PREFIX"; then
    warn "KYSEC: could not mark $PREFIX as exec-trusted; add it to the KYSEC exec whitelist and rerun the installer"
  fi
fi

install -d -m 0755 "$ETC" "$STATE_DIR" "$ENGINE_DIR" "$RUN_DIR"
install -d -m 0755 "$DATA_DIR" "$DATA_DIR/config" "$DATA_DIR/files" "$DATA_DIR/pgdata" "$DATA_DIR/redis" "$DATA_DIR/logs" "$DATA_DIR/secrets" "$DATA_DIR/backups"
chmod 0700 "$DATA_DIR" "$DATA_DIR/secrets" "$DATA_DIR/backups"
chmod 0750 "$DATA_DIR/config"
chown 1000:1000 "$DATA_DIR/files" 2>/dev/null || true
chown 999:1000 "$DATA_DIR/redis" 2>/dev/null || true
chown 999:999 "$DATA_DIR/pgdata" 2>/dev/null || true

printf '%s\n' "$VERSION" > "$DATA_DIR/.weknora"
if [ ! -f "$DATA_DIR/config/config.yaml" ]; then
  install -m 0644 "$PREFIX/config/config.yaml" "$DATA_DIR/config/config.yaml"
fi

# ---------------------------------------------------------------- secrets/config
ENV_FILE="$DATA_DIR/config/weknora.env"
if [ ! -s "$ENV_FILE" ]; then
  if [ -s "$DATA_DIR/pgdata/PG_VERSION" ]; then
    die "existing database found but $ENV_FILE is missing; refusing to generate new keys (encrypted data would be unreadable)"
  fi
  rand_hex() {
    local n=$1
    if command -v openssl >/dev/null 2>&1; then openssl rand -hex "$n"; else od -An -N"$n" -tx1 /dev/urandom | tr -d ' \n'; fi
  }
  umask 077
  cat > "$ENV_FILE" <<EOF
# WeKnora shared instance configuration. Root-only; contains credentials.
WK_DATA_DIR=$DATA_DIR
WK_BIND_ADDRESS=$BIND_ADDRESS
APP_PORT=$APP_PORT
FRONTEND_PORT=$FRONTEND_PORT
TZ=Asia/Shanghai
MAX_FILE_SIZE_MB=200
MAX_SKILL_BUNDLE_SIZE_MB=256
SYSTEM_AES_KEY=$(rand_hex 16)
JWT_SECRET=$(rand_hex 32)
DB_PASSWORD=$(rand_hex 24)
REDIS_PASSWORD=$(rand_hex 24)
GRPC_AUTH_TOKEN=$(rand_hex 32)
WEKNORA_BOOTSTRAP_SYSTEM_ADMIN_EMAIL=admin@weknora.local
WEKNORA_AUTH_DEFAULT_TENANT_MODE=create_personal
WEKNORA_TENANT_SELF_SERVICE_CREATION_ENABLED=true
WEKNORA_TENANT_ENABLE_CROSS_TENANT_ACCESS=false
WEKNORA_TENANT_ENABLE_RBAC=true
WEKNORA_TENANT_DEFAULT_STORAGE_QUOTA_GB=10
DISABLE_REGISTRATION=false
WEKNORA_INVITATION_TTL=168h
WEKNORA_AUDIT_RETENTION_DAYS=90
OLLAMA_BASE_URL=http://host.docker.internal:11434
OLLAMA_OPTIONAL=true
SSRF_WHITELIST_EXTRA=searxng,qdrant,milvus,weaviate,doris-fe,doris-be,minio,host.docker.internal,127.0.0.1,localhost
FRONTEND_BASE_URL=$PUBLIC_URL
EOF
  chmod 0600 "$ENV_FILE"
else
  # Keep the existing secrets/config. Ensure file mode is root-only.
  chmod 0600 "$ENV_FILE"
fi

umask 022
cat > "$INSTANCE_FILE" <<EOF
WK_VERSION=$VERSION
WK_DATA_DIR=$DATA_DIR
WK_BIND_ADDRESS=$BIND_ADDRESS
WK_APP_PORT=$APP_PORT
WK_FRONTEND_PORT=$FRONTEND_PORT
WK_UI_URL=$PUBLIC_URL
EOF
chmod 0644 "$INSTANCE_FILE"

# ---------------------------------------------------------------- Docker daemon config
cat > /etc/weknora/daemon.json <<EOF
{
  "data-root": "$ENGINE_DIR",
  "exec-root": "/run/weknora/docker",
  "pidfile": "/run/weknora/docker.pid",
  "hosts": ["unix:///run/weknora/docker.sock"],
  "bip": "172.30.0.1/16",
  "default-address-pools": [{"base": "172.31.0.0/16", "size": 24}],
  "iptables": true,
  "ip6tables": false,
  "ip-forward": true,
  "ip-masq": true,
  "userland-proxy": true,
  "live-restore": false,
  "exec-opts": ["native.cgroupdriver=$CGROUP_DRIVER"],
  "log-driver": "json-file",
  "log-opts": {"max-size": "50m", "max-file": "3"}
}
EOF
chmod 0644 /etc/weknora/daemon.json

cat > /etc/modules-load.d/weknora.conf <<'EOF'
overlay
br_netfilter
nf_tables
ip_tables
iptable_nat
iptable_filter
ip6_tables
ip_set
xt_set
EOF
cat > /etc/sysctl.d/99-weknora.conf <<'EOF'
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 0
EOF
sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true

# ---------------------------------------------------------------- start dedicated Docker
log "starting dedicated Docker daemon"
systemctl daemon-reload
systemctl enable weknora-docker.service >/dev/null
if ! systemctl restart weknora-docker.service; then
  journalctl -u weknora-docker.service -n 60 --no-pager >&2 || true
  die "weknora-docker.service failed to start"
fi
ok=0
for _ in $(seq 1 60); do
  if DOCKER_HOST=unix:///run/weknora/docker.sock "$PREFIX/bin/docker" info >/dev/null 2>&1; then ok=1; break; fi
  sleep 2
done
if [ "$ok" -ne 1 ]; then
  journalctl -u weknora-docker.service -n 80 --no-pager >&2 || true
  die "Docker daemon did not become ready"
fi

# ---------------------------------------------------------------- load offline images
log "loading offline images (this can take several minutes)"
shopt -s nullglob
image_count=0
for f in "$PAYLOAD_DIR"/images/*.tar; do
  log "  $(basename "$f")"
  DOCKER_HOST=unix:///run/weknora/docker.sock "$PREFIX/bin/docker" load -i "$f" >/dev/null
  image_count=$((image_count + 1))
done
shopt -u nullglob
[ "$image_count" -gt 0 ] || die "no image tar files found in payload"

if kysec_tools_present; then
  log "KYSEC: marking Docker image data under $ENGINE_DIR as exec-trusted"
  if ! kysec_trust_tree "$ENGINE_DIR"; then
    warn "KYSEC: could not mark Docker image data as exec-trusted; containers may be blocked by KYSEC"
  fi
fi

# ---------------------------------------------------------------- start stack
log "starting WeKnora stack"
systemctl enable weknora.service >/dev/null
if ! systemctl restart weknora.service; then
    journalctl -u weknora.service -n 80 --no-pager >&2 || true
    die "weknora.service failed to start"
fi

# Expose host loopback LM Studio (127.0.0.1:1234) on the Docker network
# gateway so containers can use host.docker.internal:1234. This is best
# effort: if LM Studio already binds the gateway address/port, WeKnora can
# still reach it directly and the installer should not fail.
systemctl enable weknora-host-bridge.service >/dev/null 2>&1 || true
if ! systemctl restart weknora-host-bridge.service; then
  warn "weknora-host-bridge.service failed to start; if LM Studio already listens on the Docker gateway, WeKnora can still use it directly"
  journalctl -u weknora-host-bridge.service -n 40 --no-pager >&2 || true
fi

log "waiting for API health on 127.0.0.1:$APP_PORT (up to 5 minutes)"
healthy=0
streak=0
for _ in $(seq 1 150); do
  if curl -fsS --max-time 5 "http://127.0.0.1:$APP_PORT/health" >/dev/null 2>&1 &&
     curl -fsS --max-time 5 "http://127.0.0.1:$APP_PORT/api/v1/auth/config" >/dev/null 2>&1; then
    streak=$((streak + 1))
    if [ "$streak" -ge 3 ]; then healthy=1; break; fi
  else
    streak=0
  fi
  sleep 2
done
if [ "$healthy" -ne 1 ]; then
  echo "--- recent app log ---" >&2
  DOCKER_HOST=unix:///run/weknora/docker.sock "$PREFIX/bin/docker" logs --tail=80 weknora-app-1 >&2 2>/dev/null || true
  echo "--- recent postgres log ---" >&2
  DOCKER_HOST=unix:///run/weknora/docker.sock "$PREFIX/bin/docker" logs --tail=40 weknora-postgres-1 >&2 2>/dev/null || true
  die "WeKnora API did not become healthy; check: weknora logs"
fi
log "API is healthy"

# ---------------------------------------------------------------- create bootstrap admin
ADMIN_FILE="$DATA_DIR/secrets/admin-login.txt"
if [ ! -s "$ADMIN_FILE" ]; then
  if ! bash "$PREFIX/scripts/provision-admin.sh" \
      --api-url "http://127.0.0.1:$APP_PORT" \
      --ui-url "$PUBLIC_URL" \
      --out "$ADMIN_FILE"; then
    warn "automatic admin registration failed (the account may already exist); register/login through the UI or inspect the logs"
  fi
fi

log "installation complete"
cat <<EOF

  Web UI:      $PUBLIC_URL
  API:         http://127.0.0.1:$APP_PORT/api/v1
  Data dir:    $DATA_DIR
  Admin file:  $ADMIN_FILE (root only; read with: sudo cat $ADMIN_FILE)
  Version:     $VERSION
  Services:    weknora-docker.service + weknora.service + weknora-host-bridge.service
  Diagnostics: weknora status ; weknora logs ; weknora backup
  Uninstall:   weknora uninstall   (data is preserved)

Next steps:
  1. Read the admin credentials, open the Web UI and log in.
  2. Add a model provider and embedding model under Settings.
  3. Create a team workspace, invite members, or share a knowledge base to an organization.
  4. Read /opt/weknora/docs/README-Linux.md for remote access, firewall and backup notes.

EOF
