#!/bin/bash
# WSL boot/init script for the shared WeKnora standard stack (no systemd).
# --once: initialize, load images, start the stack, wait for health and exit.
# default: keep running as a watchdog while the Windows scheduled task holds
#          the WSL session open.
set -uo pipefail

export PATH=/opt/weknora/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export DOCKER_HOST=unix:///run/weknora/docker.sock
DATA=/srv/weknora
DATA_ENV="$DATA/config/weknora.env"
COMPOSE_BIN=/opt/weknora/bin/docker-compose
COMPOSE_FILE=/opt/weknora/compose/docker-compose.yml
VERSION=$(tr -d '[:space:]' < /opt/weknora/VERSION 2>/dev/null || echo unknown)
ONCE=0
[ "${1:-}" = "--once" ] && ONCE=1

# The Windows host is reachable from WSL through the IPv4 default gateway.
# Pass it to Compose so the containers' host.docker.internal entry points at
# Windows (where LM Studio/Ollama run), not at the WSL VM itself. The address
# is recomputed on every boot, so WSL restarts do not leave a stale mapping.
WINDOWS_HOST_IP=$(ip -4 route show default 2>/dev/null | awk '{print $3; exit}')
if [ -n "${WINDOWS_HOST_IP:-}" ]; then
  export WK_WINDOWS_HOST_IP="$WINDOWS_HOST_IP"
fi

mkdir -p "$DATA/logs"
log() { printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$DATA/logs/boot.log" >&2; }

compose() {
  "$COMPOSE_BIN" --project-name weknora --env-file "$DATA_ENV" -f "$COMPOSE_FILE" "$@"
}

rand_hex() {
  local n=$1
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "$n"
  else
    od -An -N"$n" -tx1 /dev/urandom | tr -d ' \n'
  fi
}

init_config() {
  local want_app=${WK_APP_PORT:-}
  local want_ui=${WK_FRONTEND_PORT:-}
  local want_url=${WK_UI_URL:-}

  install -d -m 0700 "$DATA"
  install -d -m 0750 "$DATA/config" "$DATA/files" "$DATA/pgdata" "$DATA/redis" "$DATA/secrets" "$DATA/backups" "$DATA/logs"
  chown 1000:1000 "$DATA/files" 2>/dev/null || true
  chown 999:1000 "$DATA/redis" 2>/dev/null || true
  chown 999:999 "$DATA/pgdata" 2>/dev/null || true
  install -d -m 0700 "$DATA/secrets" "$DATA/backups"

  if [ ! -s "$DATA_ENV" ]; then
    local app_port=${want_app:-18080}
    local ui_port=${want_ui:-18081}
    [ -n "$want_url" ] || want_url="http://127.0.0.1:$ui_port"
    umask 077
    cat > "$DATA_ENV" <<EOF
# WeKnora shared instance configuration (WSL). Root-only; contains credentials.
WK_DATA_DIR=$DATA
WK_BIND_ADDRESS=0.0.0.0
APP_PORT=$app_port
FRONTEND_PORT=$ui_port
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
FRONTEND_BASE_URL=$want_url
EOF
    chmod 0600 "$DATA_ENV"
    umask 022
    log "initialized configuration: ports $app_port/$ui_port, UI $want_url"
  else
    chmod 0600 "$DATA_ENV"
  fi

  if [ ! -f "$DATA/config/config.yaml" ]; then
    install -m 0644 /opt/weknora/config/config.yaml "$DATA/config/config.yaml"
  fi
  printf '%s\n' "$VERSION" > "$DATA/.weknora"

  install -d -m 0755 /etc/weknora
  cat > /etc/weknora/daemon.json <<'EOF'
{
  "data-root": "/var/lib/weknora/engine",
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
  "log-driver": "json-file",
  "log-opts": {"max-size": "50m", "max-file": "3"}
}
EOF

  # shellcheck disable=SC1090
  . "$DATA_ENV"
  cat > /etc/weknora/instance.env <<EOF
WK_VERSION=$VERSION
WK_DATA_DIR=$DATA
WK_BIND_ADDRESS=${WK_BIND_ADDRESS:-0.0.0.0}
WK_APP_PORT=${APP_PORT:-18080}
WK_FRONTEND_PORT=${FRONTEND_PORT:-18081}
WK_UI_URL=${FRONTEND_BASE_URL:-http://127.0.0.1:${FRONTEND_PORT:-18081}}
EOF
}

start_docker() {
  if docker info >/dev/null 2>&1; then return 0; fi
  modprobe overlay >/dev/null 2>&1 || true
  modprobe br_netfilter >/dev/null 2>&1 || true
  modprobe nf_tables >/dev/null 2>&1 || true
  modprobe ip_tables >/dev/null 2>&1 || true
  modprobe iptable_nat >/dev/null 2>&1 || true
  modprobe iptable_filter >/dev/null 2>&1 || true
  sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
  install -d -m 0700 /var/lib/weknora/engine /run/weknora
  log "starting dockerd"
  setsid /opt/weknora/bin/dockerd --config-file /etc/weknora/daemon.json \
    >> "$DATA/logs/dockerd.log" 2>&1 < /dev/null &
  local i
  for i in $(seq 1 60); do
    if docker info >/dev/null 2>&1; then log "dockerd ready"; return 0; fi
    sleep 2
  done
  log "dockerd failed to start"
  tail -n 40 "$DATA/logs/dockerd.log" >> "$DATA/logs/boot.log" 2>/dev/null || true
  return 1
}

images_loaded() {
  docker image inspect wechatopenai/weknora-app:v0.9.1 >/dev/null 2>&1 &&
  docker image inspect wechatopenai/weknora-ui:v0.9.1 >/dev/null 2>&1 &&
  docker image inspect wechatopenai/weknora-docreader:v0.9.1 >/dev/null 2>&1 &&
  docker image inspect paradedb/paradedb:v0.25.11-pg17 >/dev/null 2>&1 &&
  docker image inspect redis:7.0-alpine >/dev/null 2>&1
}

load_images() {
  if images_loaded; then
    return 0
  fi
  local found=0 f
  for f in /opt/weknora/images/*.tar; do
    [ -f "$f" ] || continue
    log "loading image $(basename "$f")"
    docker load -i "$f" >/dev/null || { log "failed to load $f"; return 1; }
    found=1
  done
  if [ "$found" -eq 0 ]; then
    log "images are missing and no image tars are present"
    return 1
  fi
  images_loaded || { log "images incomplete after load"; return 1; }
  # The Docker image store now owns a copy; keep the initial package small on disk.
  rm -f /opt/weknora/images/*.tar
  log "offline images loaded"
  return 0
}

wait_health() {
  local i streak=0
  for i in $(seq 1 150); do
    if curl -fsS --max-time 5 "http://127.0.0.1:${APP_PORT:-18080}/health" >/dev/null 2>&1 &&
       curl -fsS --max-time 5 "http://127.0.0.1:${APP_PORT:-18080}/api/v1/auth/config" >/dev/null 2>&1; then
      streak=$((streak + 1))
      if [ "$streak" -ge 3 ]; then return 0; fi
    else
      streak=0
    fi
    sleep 2
  done
  return 1
}

ensure_stack() {
  compose up -d >/dev/null || return 1
  return 0
}

provision_admin() {
  local admin_file="$DATA/secrets/admin-login.txt"
  [ -s "$admin_file" ] && return 0
  /opt/weknora/scripts/provision-admin.sh \
    --api-url "http://127.0.0.1:${APP_PORT:-18080}" \
    --ui-url "${FRONTEND_BASE_URL:-http://127.0.0.1:${FRONTEND_PORT:-18081}}" \
    --out "$admin_file" >/dev/null 2>&1 || true
  [ -s "$admin_file" ]
}

log "WeKnora WSL boot start (version $VERSION)"
init_config
if ! start_docker; then log "aborting: docker unavailable"; exit 1; fi
if ! load_images; then log "aborting: images unavailable"; exit 1; fi
if ! ensure_stack; then log "aborting: compose up failed"; exit 1; fi
if ! wait_health; then
  log "aborting: API did not become healthy"
  docker logs --tail=60 weknora-app-1 >> "$DATA/logs/boot.log" 2>&1 || true
  exit 1
fi
provision_admin || log "automatic admin provisioning failed; check logs"
log "WeKnora is ready: ports ${APP_PORT:-18080}/${FRONTEND_PORT:-18081}"

if [ "$ONCE" -eq 1 ]; then
  log "single-shot initialization complete"
  exit 0
fi

# Keep the WSL session alive for the Windows scheduled task and restart the
# stack if the daemon or containers disappear.
while true; do
  sleep 30
  if ! docker info >/dev/null 2>&1; then
    log "dockerd disappeared; exiting so the Windows task can restart"
    exit 1
  fi
  provision_admin || true
  if ! curl -fsS --max-time 5 "http://127.0.0.1:${APP_PORT:-18080}/health" >/dev/null 2>&1; then
    log "API not healthy; ensuring compose stack is up"
    compose up -d >/dev/null 2>&1 || true
  fi
done
