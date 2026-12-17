#!/bin/bash
# Build the offline Linux installer (.run) for the shared standard WeKnora
# stack. Run on a Linux build host with Docker and network access. An image
# cache can be pre-populated under <work>/images to build offline.
# Go is required to build the small weknora-host-bridge relay binary.
#
#   ./build/build-linux-package.sh [--arch x86_64|aarch64] [--flavor LABEL] [--runc BINARY] [output-dir]
#
# The target machine needs no network and no preinstalled Docker.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
OUT_DIR=""
ARCH=${WEKNORA_LINUX_ARCH:-x86_64}
FLAVOR=${WEKNORA_LINUX_FLAVOR:-}
RUNC_OVERRIDE=${WEKNORA_LINUX_RUNC:-}
VERSION=0.9.1
DOCKER_VERSION=29.7.2
COMPOSE_VERSION=5.8.1

usage() {
  cat <<'EOF'
Usage: build-linux-package.sh [--arch x86_64|aarch64] [--flavor LABEL] [--runc BINARY] [output-dir]

Environment:
  WEKNORA_LINUX_ARCH       x86_64 (default) or aarch64
  WEKNORA_LINUX_FLAVOR     Optional package label (for example KylinV10)
  WEKNORA_LINUX_RUNC       Optional runc binary override (required for KylinV10)
  WEKNORA_LINUX_BUILD_DIR  Work directory (default: .build/linux-<arch>)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --arch) [ $# -ge 2 ] || { echo "--arch needs a value" >&2; exit 1; }; ARCH=$2; shift 2 ;;
    --flavor) [ $# -ge 2 ] || { echo "--flavor needs a value" >&2; exit 1; }; FLAVOR=$2; shift 2 ;;
    --runc) [ $# -ge 2 ] || { echo "--runc needs a value" >&2; exit 1; }; RUNC_OVERRIDE=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    --*) echo "unknown option: $1" >&2; usage >&2; exit 1 ;;
    *) OUT_DIR=$1; shift ;;
  esac
done
OUT_DIR=${OUT_DIR:-"$ROOT/dist"}

case "$ARCH" in
  x86_64|amd64)
    PACKAGE_ARCH=x86_64
    DOCKER_ARCH=x86_64
    DOCKER_PLATFORM=amd64
    COMPOSE_ASSET=docker-compose-linux-x86_64
    DOCKER_SHA256=803d433f226db4776e1768fd319fc6c6e4935a456acf84fcc0080818b854bc8f
    COMPOSE_SHA256=cf2713394ca63900da5d00e0be12045634cea93a504e1ab2f2ae24eed7f2d359
    ;;
  aarch64|arm64)
    PACKAGE_ARCH=aarch64
    DOCKER_ARCH=aarch64
    DOCKER_PLATFORM=arm64
    COMPOSE_ASSET=docker-compose-linux-aarch64
    DOCKER_SHA256=43d143448adf2c2787704e7d7704fd6d62d367a54c5edaef0a3f75509cb0938d
    COMPOSE_SHA256=e169103deb35aa6633a78eca0a2a0658275d573dd689a33c839c71badfa00cce
    ;;
  *) echo "unsupported architecture: $ARCH (use x86_64 or aarch64)" >&2; exit 1 ;;
esac

case "$FLAVOR" in
  ""|*[!A-Za-z0-9._-]*) [ -z "$FLAVOR" ] || { echo "invalid flavor: $FLAVOR" >&2; exit 1; } ;;
esac
FLAVOR_SUFFIX=""
if [ -n "$FLAVOR" ]; then FLAVOR_SUFFIX="-$FLAVOR"; fi

if [ "$FLAVOR" = "KylinV10" ] && [ -z "$RUNC_OVERRIDE" ]; then
  echo "KylinV10 packages require --runc (use runc 1.3.5; Docker 29.7.2's runc 1.4.3 fails on old Kylin kernels)" >&2
  exit 1
fi
if [ -n "$RUNC_OVERRIDE" ]; then
  [ -f "$RUNC_OVERRIDE" ] && [ -x "$RUNC_OVERRIDE" ] || { echo "--runc is not an executable file: $RUNC_OVERRIDE" >&2; exit 1; }
fi

WORK=${WEKNORA_LINUX_BUILD_DIR:-"$ROOT/.build/linux-$PACKAGE_ARCH"}
CACHE="$WORK/cache"
PAYLOAD="$WORK/payload"
IMAGES_DIR="$WORK/images"
DOCKER_TAR="$CACHE/docker-${DOCKER_VERSION}-${DOCKER_ARCH}.tgz"
COMPOSE_CACHE="$CACHE/$COMPOSE_ASSET"
DOCKER_URL="https://mirrors.aliyun.com/docker-ce/linux/static/stable/${DOCKER_ARCH}/docker-${DOCKER_VERSION}.tgz"
COMPOSE_URL="https://github.com/docker/compose/releases/download/v${COMPOSE_VERSION}/${COMPOSE_ASSET}"

# image|tar-file-name
IMAGES=(
  "wechatopenai/weknora-app:v0.9.1|weknora-app.tar"
  "wechatopenai/weknora-ui:v0.9.1|weknora-ui.tar"
  "wechatopenai/weknora-docreader:v0.9.1|weknora-docreader.tar"
  "paradedb/paradedb:v0.25.11-pg17|paradedb.tar"
  "redis:7.0-alpine|redis.tar"
)

for c in curl tar gzip sha256sum awk sed go; do
  command -v "$c" >/dev/null 2>&1 || { echo "missing build dependency: $c" >&2; exit 1; }
done

mkdir -p "$CACHE" "$OUT_DIR" "$IMAGES_DIR"
if [ ! -s "$DOCKER_TAR" ]; then
  curl -fSL --retry 3 "$DOCKER_URL" -o "$DOCKER_TAR"
fi
echo "$DOCKER_SHA256  $DOCKER_TAR" | sha256sum -c -
if [ ! -s "$COMPOSE_CACHE" ]; then
  curl -fSL --retry 3 "$COMPOSE_URL" -o "$COMPOSE_CACHE"
fi
echo "$COMPOSE_SHA256  $COMPOSE_CACHE" | sha256sum -c -

rm -rf "$PAYLOAD"
mkdir -p "$PAYLOAD"/{bin,images,compose,config,scripts,systemd,docs}
tar -xzf "$DOCKER_TAR" -C "$CACHE"
cp -f "$CACHE/docker/"* "$PAYLOAD/bin/"
if [ -n "$RUNC_OVERRIDE" ]; then
  cp -f "$RUNC_OVERRIDE" "$PAYLOAD/bin/runc"
  chmod 0755 "$PAYLOAD/bin/runc"
  echo "[build] runc override: $RUNC_OVERRIDE"
fi
cp -f "$COMPOSE_CACHE" "$PAYLOAD/bin/docker-compose"
cp -f "$ROOT/installer/linux/bin/weknora" "$PAYLOAD/bin/weknora"
(cd "$ROOT/installer/linux/hostbridge" && \
  CGO_ENABLED=0 GOOS=linux GOARCH="$DOCKER_PLATFORM" \
  go build -trimpath -buildvcs=false -ldflags "-s -w" -o "$PAYLOAD/bin/weknora-host-bridge" .)
cp -f "$ROOT/installer/linux/compose/docker-compose.yml" "$PAYLOAD/compose/"
cp -f "$ROOT/installer/linux/config/config.yaml" "$PAYLOAD/config/"
cp -f "$ROOT/installer/linux/scripts/"* "$PAYLOAD/scripts/"
cp -f "$ROOT/installer/linux/systemd/"* "$PAYLOAD/systemd/"
cp -f "$ROOT/installer/linux/docs/README-Linux.md" "$PAYLOAD/docs/"
cp -f "$ROOT/installer/linux/install.sh" "$PAYLOAD/install.sh"
printf '%s\n' "$VERSION" > "$PAYLOAD/version"
printf '%s\n' "$PACKAGE_ARCH" > "$PAYLOAD/arch"
if [ -n "$FLAVOR" ]; then printf '%s\n' "$FLAVOR" > "$PAYLOAD/flavor"; fi
chmod 0755 "$PAYLOAD/install.sh" "$PAYLOAD"/bin/* "$PAYLOAD"/scripts/*

need_pull=0
for spec in "${IMAGES[@]}"; do
  image=${spec%%|*}; name=${spec##*|}
  if [ ! -s "$IMAGES_DIR/$name" ]; then need_pull=1; fi
done
if [ "$need_pull" -eq 1 ]; then
  command -v docker >/dev/null 2>&1 || { echo "missing build dependency: docker (needed for image export)" >&2; exit 1; }
  docker info >/dev/null 2>&1 || { echo "Docker daemon is not reachable" >&2; exit 1; }
fi

for spec in "${IMAGES[@]}"; do
  image=${spec%%|*}; name=${spec##*|}
  if [ -s "$IMAGES_DIR/$name" ]; then
    echo "[build] reusing image cache: images/$name"
  else
    echo "[build] pulling $image (linux/$DOCKER_PLATFORM)"
    docker pull --platform "linux/$DOCKER_PLATFORM" "$image"
    docker save -o "$IMAGES_DIR/$name" "$image"
  fi
  cp -f "$IMAGES_DIR/$name" "$PAYLOAD/images/$name"
done

cd "$PAYLOAD"
find . -type f ! -name SHA256SUMS -print0 | LC_ALL=C sort -z | xargs -0 sha256sum > SHA256SUMS
tar --use-compress-program='gzip -6' -cf "$WORK/payload.tar.gz" .
cd "$WORK"
PKG_NAME="WeKnora-Linux-${PACKAGE_ARCH}${FLAVOR_SUFFIX}-v${VERSION}-offline.run"
cat "$ROOT/installer/linux/run-header.sh" "$WORK/payload.tar.gz" > "$WORK/$PKG_NAME"
chmod 0755 "$WORK/$PKG_NAME"
cp -f "$WORK/$PKG_NAME" "$OUT_DIR/"
(cd "$OUT_DIR" && sha256sum "$PKG_NAME" > "$PKG_NAME.sha256")
echo "[build] done: $OUT_DIR/$PKG_NAME"
