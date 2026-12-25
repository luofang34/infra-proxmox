#!/usr/bin/env bash
# Apply (create or converge) an OIDC realm, RBAC group tiers, optional tenant
# resource pools, and ACLs on a PVE node from a proxmox/oidc-*.env declaration,
# then verify the authorize hop end to end.
#
# Idempotent: safe to re-run any time, including on stock PVE or after rebuilding
# onto proxmox-nixos.
#
# Usage:
#   lib/apply-oidc-realm.sh proxmox/oidc-sokoly-staging.env [root@node]
#   OIDC_CLIENT_KEY=<secret> lib/apply-oidc-realm.sh proxmox/oidc-rauthy.env [root@node]
#
# For public PKCE (S256) clients (e.g. Sokoly Rauthy `proxmox` client), leave
# OIDC_CLIENT_KEY unset — PVE 9's proxmox-openid omits the client secret and
# sends S256 PKCE natively.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/common.sh"

ENV_FILE="${1:?usage: [OIDC_CLIENT_KEY=<secret>] apply-oidc-realm.sh proxmox/oidc-<realm>.env [root@node]}"
NODE_SSH="${2:-root@192.168.89.5}"

# shellcheck disable=SC1090
source "${ENV_FILE}"
require_var REALM
require_var ISSUER_URL
require_var CLIENT_ID
require_var USERNAME_CLAIM

NODE_HOST="${NODE_SSH#*@}"
REDIRECT_URL="${REDIRECT_URL:-https://${NODE_HOST}:8006}"
AUTOCREATE="${AUTOCREATE:-1}"
PROMPT="${PROMPT:-login}"
SCOPES="${SCOPES:-openid email profile groups}"
GROUPS_CLAIM="${GROUPS_CLAIM:-}"
GROUPS_AUTOCREATE="${GROUPS_AUTOCREATE:-0}"
GROUPS_OVERWRITE="${GROUPS_OVERWRITE:-1}"
ENABLE_RBAC_TIERS="${ENABLE_RBAC_TIERS:-1}"

common_args="--issuer-url '${ISSUER_URL}' --client-id '${CLIENT_ID}' --autocreate ${AUTOCREATE} --prompt '${PROMPT}' --scopes '${SCOPES}'"
if [[ -n "${OIDC_CLIENT_KEY:-}" ]]; then
  common_args="${common_args} --client-key '${OIDC_CLIENT_KEY}'"
fi
if [[ -n "${GROUPS_CLAIM}" ]]; then
  common_args="${common_args} --groups-claim '${GROUPS_CLAIM}' --groups-autocreate ${GROUPS_AUTOCREATE} --groups-overwrite ${GROUPS_OVERWRITE}"
fi

echo "== realm '${REALM}' on ${NODE_SSH} =="
# shellcheck disable=SC2029
if ssh "${NODE_SSH}" "pveum realm list --output-format json" | grep -q "\"${REALM}\""; then
  # username-claim is fixed at creation; PVE refuses it on modify.
  # shellcheck disable=SC2029
  ssh "${NODE_SSH}" "pveum realm modify '${REALM}' ${common_args}"
  echo "converged existing realm"
else
  # shellcheck disable=SC2029
  ssh "${NODE_SSH}" "pveum realm add '${REALM}' --type openid --username-claim '${USERNAME_CLAIM}' ${common_args}"
  echo "created realm"
fi

ensure_group() {
  local group="$1" comment="$2"
  # shellcheck disable=SC2029
  if ssh "${NODE_SSH}" "pveum group list --output-format json" | grep -q "\"${group}\""; then
    # shellcheck disable=SC2029
    ssh "${NODE_SSH}" "pveum group modify '${group}' --comment '${comment}'"
  else
    # shellcheck disable=SC2029
    ssh "${NODE_SSH}" "pveum group add '${group}' --comment '${comment}'"
  fi
}

if [[ "${ENABLE_RBAC_TIERS}" == "1" ]]; then
  echo "== RBAC group tiers (realm suffix '-${REALM}') =="
  admin_grp="proxmox-admin-${REALM}"
  op_grp="proxmox-operator-${REALM}"
  aud_grp="proxmox-auditor-${REALM}"

  ensure_group "${admin_grp}" "Full Proxmox administrators (${REALM})"
  ensure_group "${op_grp}" "VM/storage operators (${REALM})"
  ensure_group "${aud_grp}" "Read-only auditors (${REALM})"

  # shellcheck disable=SC2029
  ssh "${NODE_SSH}" "pveum acl modify / --groups '${admin_grp}' --roles Administrator --propagate 1"
  # shellcheck disable=SC2029
  ssh "${NODE_SSH}" "pveum acl modify /vms --groups '${op_grp}' --roles PVEVMAdmin --propagate 1"
  # shellcheck disable=SC2029
  ssh "${NODE_SSH}" "pveum acl modify /storage --groups '${op_grp}' --roles PVEDatastoreUser --propagate 1"
  # shellcheck disable=SC2029
  ssh "${NODE_SSH}" "pveum acl modify /nodes --groups '${op_grp}' --roles PVEAuditor --propagate 1"
  # shellcheck disable=SC2029
  ssh "${NODE_SSH}" "pveum acl modify / --groups '${aud_grp}' --roles PVEAuditor --propagate 1"
  echo "  Administrator on /       -> ${admin_grp}"
  echo "  Operator roles           -> ${op_grp}"
  echo "  PVEAuditor on /          -> ${aud_grp}"
fi

if [[ -n "${TENANT_POOLS:-}" ]]; then
  echo "== tenant resource pools =="
  for tenant in ${TENANT_POOLS}; do
    tgrp="proxmox-pool-${tenant}-${REALM}"
    # shellcheck disable=SC2029
    if ! ssh "${NODE_SSH}" "pvesh get /pools --output-format json" | grep -q "\"${tenant}\""; then
      # shellcheck disable=SC2029
      ssh "${NODE_SSH}" "pvesh create /pools --poolid '${tenant}' --comment 'Tenant pool: ${tenant}'"
    fi
    ensure_group "${tgrp}" "Tenant pool admin: ${tenant} (${REALM})"
    # shellcheck disable=SC2029
    ssh "${NODE_SSH}" "pveum acl modify '/pool/${tenant}' --groups '${tgrp}' --roles PVEVMAdmin --propagate 1"
    echo "  PVEVMAdmin on /pool/${tenant} -> ${tgrp}"
  done
fi

if [[ -n "${ADMIN_USERS:-}" ]]; then
  echo "== legacy per-user admin ACLs =="
  for email in ${ADMIN_USERS}; do
    userid="${email}@${REALM}"
    # shellcheck disable=SC2029
    ssh "${NODE_SSH}" "pveum user add '${userid}' --comment 'OIDC operator (ACL declared in infra-proxmox)' 2>/dev/null || true"
    # shellcheck disable=SC2029
    ssh "${NODE_SSH}" "pveum acl modify / --users '${userid}' --roles Administrator"
    echo "  Administrator on / -> ${userid}"
  done
fi

echo "== verify the authorize hop (no browser needed) =="
# shellcheck disable=SC2029
AUTH_URL=$(ssh "${NODE_SSH}" "pvesh create /access/openid/auth-url --realm '${REALM}' --redirect-url '${REDIRECT_URL}' --output-format json" | tr -d '"')
echo "authorize URL: ${AUTH_URL%%\?*}?..."
fail=0
case "${AUTH_URL}" in
  "${ISSUER_URL}"*) echo "  ok: issued by our IdP" ;;
  *) echo "  FAIL: unexpected issuer in ${AUTH_URL}" ; fail=1 ;;
esac
if printf '%s\n' "${AUTH_URL}" | grep -q "client_id=${CLIENT_ID}"; then
  echo "  ok: client_id"
else
  echo "  FAIL: client_id missing"
  fail=1
fi
if printf '%s\n' "${AUTH_URL}" | grep -q "prompt=${PROMPT}"; then
  echo "  ok: prompt=${PROMPT}"
else
  echo "  FAIL: prompt=${PROMPT} missing"
  fail=1
fi
if printf '%s\n' "${AUTH_URL}" | grep -q "code_challenge="; then
  echo "  ok: PKCE code_challenge sent (S256)"
else
  echo "  FAIL: PKCE code_challenge missing"
  fail=1
fi
exit ${fail}
