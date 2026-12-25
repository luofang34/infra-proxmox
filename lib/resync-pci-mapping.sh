#!/usr/bin/env bash
# Resync /etc/pve/mapping/pci.cfg iommugroup fields to the live kernel.
#
# Proxmox stores a snapshot iommugroup= in each mapping and validates it on
# `qm start`. A kernel/firmware re-enumeration renumbers IOMMU groups while
# PCI paths stay stable, stranding guests with:
#   PCI device mapping invalid (hardware probably changed): 'iommugroup' does not match
#
# This rewrites every iommugroup= to the group its path currently sits in,
# so the failure self-heals. The PCI path is the source of truth; the group
# number is derived, never authoritative.
#
# Safe to run on stock Proxmox VE. Idempotent. Wire it as a oneshot ordered
# after pve-cluster.service and before pve-guests.service (see the unit at
# the bottom of this file) so it runs on every boot.
#
# Usage:
#   resync-pci-mapping.sh            # rewrite in place (keeps a .bak)
#   resync-pci-mapping.sh --check    # report drift, change nothing (exit 1 if drift)
set -euo pipefail

CFG=/etc/pve/mapping/pci.cfg
mode="apply"
[ "${1:-}" = "--check" ] && mode="check"

[ -f "$CFG" ] || { echo "no $CFG — nothing to do"; exit 0; }

group_for() {
  # PCI path -> current IOMMU group, via the kernel's own view. Empty if absent.
  local path="$1" link
  link="/sys/bus/pci/devices/$path/iommu_group"
  [ -e "$link" ] && basename "$(readlink -f "$link")"
}

drift=0
tmp="$(mktemp)"
while IFS= read -r line; do
  # Mapping lines look like:  \tmap id=...,iommugroup=NN,...,path=DDDD:BB:DD.F,...
  if [[ "$line" == *iommugroup=* && "$line" == *path=* ]]; then
    path="${line##*path=}"; path="${path%%,*}"
    live="$(group_for "$path" || true)"
    cur="${line##*iommugroup=}"; cur="${cur%%,*}"
    if [ -z "$live" ]; then
      echo "WARN: $path not present on this host — leaving iommugroup=$cur unchanged" >&2
    elif [ "$live" != "$cur" ]; then
      drift=1
      echo "drift: $path  $cur -> $live"
      line="${line/iommugroup=$cur,/iommugroup=$live,}"
    fi
  fi
  printf '%s\n' "$line" >> "$tmp"
done < "$CFG"

if [ "$mode" = "check" ]; then
  rm -f "$tmp"
  [ "$drift" -eq 0 ] && echo "pci.cfg in sync with live IOMMU groups" || echo "pci.cfg has drift (run without --check to fix)"
  exit "$drift"
fi

if [ "$drift" -eq 0 ]; then
  rm -f "$tmp"; echo "pci.cfg already in sync"; exit 0
fi

cp -a "$CFG" "$CFG.bak"
install -m0640 "$tmp" "$CFG"
rm -f "$tmp"
echo "rewrote $CFG (backup at $CFG.bak)"

# ── Optional boot-time unit (stock PVE, no NixOS) ─────────────────────────
# /etc/systemd/system/pve-pci-resync.service:
#   [Unit]
#   Description=Resync PVE PCI mappings to live IOMMU groups
#   After=pve-cluster.service
#   Requires=pve-cluster.service
#   Before=pve-guests.service
#   [Service]
#   Type=oneshot
#   ExecStart=/usr/local/sbin/resync-pci-mapping.sh
#   RemainAfterExit=yes
#   [Install]
#   WantedBy=multi-user.target
