#!/bin/bash
# Load the kernel pieces a rootful Docker daemon needs and enable forwarding.
# Missing optional modules are tolerated; the preflight in install.sh reports a
# hard failure if bridging/NAT still cannot work.
set -u

MODPROBE=$(command -v modprobe || true)
[ -n "$MODPROBE" ] || for p in /sbin/modprobe /usr/sbin/modprobe; do [ -x "$p" ] && MODPROBE=$p && break; done
SYSCTL=$(command -v sysctl || true)
[ -n "$SYSCTL" ] || for p in /sbin/sysctl /usr/sbin/sysctl; do [ -x "$p" ] && SYSCTL=$p && break; done

if [ -n "${MODPROBE:-}" ]; then
  for m in overlay br_netfilter bridge nf_tables ip_tables iptable_nat iptable_filter ip6_tables ip_set xt_set; do
    "$MODPROBE" "$m" >/dev/null 2>&1 || true
  done
fi

if [ -n "${SYSCTL:-}" ]; then
  "$SYSCTL" -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
  "$SYSCTL" -w net.ipv6.conf.all.forwarding=0 >/dev/null 2>&1 || true
  for f in net.bridge.bridge-nf-call-iptables net.bridge.bridge-nf-call-ip6tables; do
    "$SYSCTL" -w "$f=1" >/dev/null 2>&1 || true
  done
fi
exit 0
