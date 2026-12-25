#!/usr/bin/env bash
# End-to-end NixOS VM install: create the VM on the Proxmox host, boot
# the custom installer ISO, then run nixos-anywhere either directly from
# this workstation (DIRECT=1) or via a remote Linux builder (BUILDER=user@host).
# Finishes by flipping boot order off the ISO and power-cycling.
#
# Usage:
#   DIRECT=1 PVE_HOST=root@<pve> lib/install-vm.sh path/to/vm.env path/to/flake-dir [flake-attr]
#   BUILDER=nix-remote@<builder> PVE_HOST=root@<pve> lib/install-vm.sh path/to/vm.env path/to/flake-dir [flake-attr]
#
# Note: The former default builder (nix-remote@192.168.89.200) is retired;
# pass BUILDER explicitly or use DIRECT=1 when running from an x86_64-linux
# host (or with the Proxmox binary cache reachable).
#
# Environment:
#   PVE_HOST  ssh destination of the hypervisor (required or default root@192.168.89.5)
#   BUILDER   ssh destination of a remote Nix builder (required unless DIRECT=1)
#   DIRECT    set to "1" to run nixos-anywhere directly from the caller host
#   CONFIRM   set to "yes" to skip create-qemu-vm.sh's interactive prompt
#
# shellcheck disable=SC2029
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

PVE_HOST="${PVE_HOST:-root@192.168.89.5}"
BUILDER="${BUILDER:-}"
DIRECT="${DIRECT:-0}"

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "usage: $0 path/to/vm.env path/to/flake-dir [flake-attr]" >&2
  exit 2
fi

if [[ "${DIRECT}" != "1" && -z "${BUILDER}" ]]; then
  echo "ERROR: set BUILDER=user@host or DIRECT=1 (the old default builder 192.168.89.200 is retired)." >&2
  exit 2
fi

VM_ENV="$1"
FLAKE_DIR="$2"

if [[ ! -f "${VM_ENV}" ]]; then
  echo "ERROR: env file not found: ${VM_ENV}" >&2
  exit 1
fi
if [[ ! -f "${FLAKE_DIR}/flake.nix" ]]; then
  echo "ERROR: no flake.nix in flake dir: ${FLAKE_DIR}" >&2
  exit 1
fi

# shellcheck source=/dev/null
source "${VM_ENV}"
FLAKE_ATTR="${3:-${NAME}}"

for var in VMID NAME; do
  if [[ -z "${!var:-}" ]]; then
    echo "ERROR: ${var} not set by env file ${VM_ENV}" >&2
    exit 1
  fi
done
if ! [[ "${VMID}" =~ ^[0-9]+$ ]]; then
  echo "ERROR: VMID must be numeric, got: ${VMID}" >&2
  exit 1
fi

if [[ "${DIRECT}" == "1" ]]; then
  echo "==> ${NAME} (VMID ${VMID}): create on ${PVE_HOST}, install .#${FLAKE_ATTR} directly"
else
  echo "==> ${NAME} (VMID ${VMID}): create on ${PVE_HOST}, install .#${FLAKE_ATTR} via ${BUILDER}"
fi

# --- 1. Create the VM on the hypervisor and boot the installer ISO ----------
if ssh "${PVE_HOST}" "qm status ${VMID}" >/dev/null 2>&1; then
  echo "==> VMID ${VMID} already exists; skipping create"
else
  REMOTE_TMP="$(ssh "${PVE_HOST}" 'mktemp -d /tmp/install-vm.XXXXXX')"
  trap 'ssh "${PVE_HOST}" "rm -rf ${REMOTE_TMP}" 2>/dev/null || true' EXIT

  scp -q "${SCRIPT_DIR}/common.sh" "${SCRIPT_DIR}/create-qemu-vm.sh" "${VM_ENV}" \
    "${PVE_HOST}:${REMOTE_TMP}/"

  ssh -t "${PVE_HOST}" \
    "CONFIRM='${CONFIRM:-}' bash ${REMOTE_TMP}/create-qemu-vm.sh ${REMOTE_TMP}/$(basename "${VM_ENV}")"
fi

ssh "${PVE_HOST}" "qm status ${VMID} | grep -q running || qm start ${VMID}"

# --- 2. Wait for the guest agent and read the installer's DHCP address ------
echo "==> waiting for the installer to come up (guest agent + DHCP)"
INSTALLER_IP=""
for _ in $(seq 1 60); do
  INSTALLER_IP="$(ssh "${PVE_HOST}" "VMID=${VMID} bash -s" <<'EOF' || true
qm guest exec "${VMID}" -- /run/current-system/sw/bin/ip -4 -br addr 2>/dev/null \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("out-data",""))' 2>/dev/null \
  | awk '$1 != "lo" && $3 != "" { split($3, a, "/"); print a[1]; exit }'
EOF
)"
  [[ -n "${INSTALLER_IP}" ]] && break
  sleep 5
done
if [[ -z "${INSTALLER_IP}" ]]; then
  echo "ERROR: no DHCP address from the guest agent after 5 minutes" >&2
  exit 1
fi
echo "==> installer is at ${INSTALLER_IP}"

# --- 3. Run nixos-anywhere (direct or via remote builder) -------------------
if [[ "${DIRECT}" == "1" ]]; then
  echo "==> running nixos-anywhere directly from this host"
  ssh-keygen -R "${INSTALLER_IP}" >/dev/null 2>&1 || true
  nix run github:nix-community/nixos-anywhere -- \
    --flake "${FLAKE_DIR}#${FLAKE_ATTR}" \
    --target-host "root@${INSTALLER_IP}"
else
  echo "==> syncing flake to ${BUILDER} and installing"
  ssh "${BUILDER}" "mkdir -p 'installs/${NAME}'"
  rsync -az --delete --exclude .git "${FLAKE_DIR}/" "${BUILDER}:installs/${NAME}/"

  ssh "${BUILDER}" "ssh-keygen -R ${INSTALLER_IP} >/dev/null 2>&1 || true"

  FWD_OPTS=(-A)
  if [[ -n "${SSH_AUTH_SOCK:-}" ]]; then
    FWD_OPTS+=(-o "IdentityAgent=${SSH_AUTH_SOCK}")
  fi

  ssh "${FWD_OPTS[@]}" "${BUILDER}" \
    "nix run github:nix-community/nixos-anywhere -- \
       --flake \"./installs/${NAME}#${FLAKE_ATTR}\" \
       --target-host \"root@${INSTALLER_IP}\""
fi

# --- 4. Boot from disk: drop the ISO, flip boot order, power-cycle ----------
echo "==> flipping boot order to disk and power-cycling"
ssh "${PVE_HOST}" \
  "qm set ${VMID} --boot order=scsi0 && { qm set ${VMID} --delete ide2 || true; } && \
   qm stop ${VMID} --timeout 60 && qm start ${VMID}"

if [[ -n "${STATIC_IP:-}" ]]; then
  ADDR="${STATIC_IP%%/*}"
  echo "==> waiting for sshd on ${ADDR}"
  for _ in $(seq 1 60); do
    if nc -z -w 3 "${ADDR}" 22 2>/dev/null; then
      echo "==> ${NAME} is up at ${ADDR}"
      echo "    (if its host key changed: ssh-keygen -R ${ADDR})"
      exit 0
    fi
    sleep 5
  done
  echo "WARNING: ${NAME} not reachable on ${ADDR}:22 after 5 minutes; check the console" >&2
  exit 1
fi

echo "==> ${NAME} installed; no STATIC_IP in env, check its address on the console"
