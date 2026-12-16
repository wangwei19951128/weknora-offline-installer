#!/bin/bash
# Keep LM Studio (host 127.0.0.1:1234) reachable from WeKnora containers.
#
# The containers use host.docker.internal -> Docker host-gateway (the default
# bridge gateway). LM Studio normally listens only on host loopback, so this
# service listens on that gateway and relays to 127.0.0.1:1234. It follows
# gateway changes.
set -u

export DOCKER_HOST=unix:///run/weknora/docker.sock
DOCKER=/opt/weknora/bin/docker
RELAY=/opt/weknora/bin/weknora-host-bridge

child=""
current=""

get_gateway() {
  "$DOCKER" network inspect bridge \
    --format '{{(index .IPAM.Config 0).Gateway}}' 2>/dev/null | tr -d '\r\n'
}

stop_child() {
  if [ -n "$child" ] && kill -0 "$child" 2>/dev/null; then
    kill "$child" 2>/dev/null || true
    wait "$child" 2>/dev/null || true
  fi
  child=""
}

trap 'stop_child; exit 0' TERM INT HUP
trap 'stop_child' EXIT

while true; do
  gw=$(get_gateway || true)
  case "$gw" in
    [0-9]*.[0-9]*.[0-9]*.[0-9]*) ;;
    *) gw="" ;;
  esac

  if [ -z "$gw" ]; then
    stop_child
    current=""
    sleep 5
    continue
  fi

  if [ -z "$child" ] || ! kill -0 "$child" 2>/dev/null; then
    stop_child
    "$RELAY" -listen "$gw:1234" -target 127.0.0.1:1234 &
    child=$!
    current="$gw"
    echo "weknora-host-bridge: listening on ${gw}:1234 -> 127.0.0.1:1234"
  elif [ "$gw" != "$current" ]; then
    stop_child
    "$RELAY" -listen "$gw:1234" -target 127.0.0.1:1234 &
    child=$!
    current="$gw"
    echo "weknora-host-bridge: rebound to ${gw}:1234 -> 127.0.0.1:1234"
  fi
  sleep 10
done
