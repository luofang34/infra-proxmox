# Proxmox-on-NixOS Architecture

Design record for the new Proxmox VE hypervisor setup built on `nixos-26.11`,
upstream `SaumonNet/proxmox-nixos` (forked locally at `../proxmox-nixos`),
unified `auth.sokoly.systems` identity, and NetBird overlay networking.

---

## 1. Unified Identity & Privilege "Blessings" (AuthN + AuthZ)

`auth.sokoly.systems` (`~/infra/infra-auth-sokoly`, Rauthy) serves **both**
public app users (passkey self-signup) and private infrastructure operators.
Infrastructure access is **default-deny**: a normal account has zero access to
Proxmox or the VPN until explicitly blessed with a Rauthy group.

```text
auth.sokoly.systems account (passkey, same identity everywhere)
  │
  ├─ Rauthy group `proxmox-*`
  │    ├─ Rauthy enforces: restrict_group_prefix = "proxmox-", force_mfa = true
  │    │  (unblessed accounts receive HTTP 403 at Rauthy before reaching PVE)
  │    └─ Proxmox OIDC realm (public PKCE S256 client, RS256, prompt=login,
  │       groups-claim="groups", groups-autocreate=0, groups-overwrite=1):
  │         • proxmox-admin     → Administrator on /
  │         • proxmox-operator  → PVEVMAdmin (/vms), PVEDatastoreUser (/storage),
  │                               PVEAuditor (/nodes)
  │         • proxmox-auditor   → PVEAuditor on /
  │         • proxmox-pool-<T>  → PVEVMAdmin scoped to /pool/<T>
  │
  └─ Rauthy group `vpn-*`
       └─ NetBird Generic OIDC + JWT group sync + JWT Allow Groups:
            • vpn-admin         → hypervisor mgmt (:22, :8006) + all subnets
            • vpn-proxmox       → Proxmox Web UI (:8006) only (no host SSH)
            • vpn-tenant-<T>    → tenant <T>'s guest subnet only
```

Key properties:
- **Zero client secret in Git or `/etc/pve/domains.cfg`:** PVE 9's
  `proxmox-openid` supports optional `client_key` and always sends S256 PKCE.
  The `proxmox` client lives declaratively in `infra-auth-sokoly/clients.nix`.
- **Clean revocation:** `groups-overwrite = 1` replaces a user's PVE groups on
  every login. Removing a `proxmox-*` group in Rauthy revokes access on the
  next login and blocks new logins immediately via `restrict_group_prefix`.
- **No accidental group pollution:** `groups-autocreate = 0` intersects
  incoming claims only against PVE groups declared in Nix (`accessControl`).
- **Break-glass stays out-of-band:** `root@pam` (configure a sops-nix
  `hashedPasswordFile` + WebAuthn 2FA) and static operator SSH keys
  (`local/ssh-keys.nix`) remain available if `auth.sokoly.systems` is down.

---

## 2. Shared-Server Isolation, VPN & Firewall (Staged)

Upstream `proxmox-nixos` leaves `pve-firewall` disabled (`# ./firewall.nix`).
**Do not rely on Proxmox's built-in firewall on NixOS.** Instead:

### Day 1 — NetBird + NixOS `nftables` host firewall (no dedicated router)
- `local.proxmox.networkIsolation` sets `services.proxmox-ve.openFirewall = false`
  so ports `80/111/443/8006` are never opened globally on all interfaces.
- Inbound `22/tcp` and `8006/tcp` are allowed **only** on `mgmtInterfaces`
  (default: `vmbr0`, NetBird `wt0`).
- Each shared tenant gets:
  1. A **Proxmox Resource Pool** (`/pool/<tenant>`) + `proxmox-pool-<tenant>`
     Rauthy group (`PVEVMAdmin` scoped strictly to that pool).
  2. An isolated bridge in `tenantBridges` with NAT masquerade outbound and
     `nftables` rules blocking tenant → host management (`:22`, `:8006`),
     tenant → LAN mgmt, and east-west traffic between different tenant bridges.
  3. A **NetBird** routing policy exposing that tenant subnet only to
     `vpn-tenant-<tenant>` peers.

### Later — Dedicated router (optional, zero rework)
When physical/edge complexity justifies a dedicated router VM (OPNsense or
NixOS router), move WAN/VLAN trunking and NAT to that router and connect each
tenant bridge to its corresponding VLAN. Rauthy groups, Proxmox Pools, OIDC
realm, and NetBird ACLs do not change.

---

## 3. Bootstrap Workflow (Without `192.168.89.200`)

The former fleet builder (`nix-remote@192.168.89.200`) is retired.
`modules/host-common.nix` and `modules/installer.nix` override the substituter
to `https://cache.saumon.network/proxmox-nixos` so installs fetch prebuilt PVE
closures directly.

1. Ensure `flake.nix` pins `github:luofang34/proxmox-nixos` (pushed from
   `../proxmox-nixos` with `pci-mapping` and `access-control`).
2. Build `.#packages.x86_64-linux.installer-iso` via the `build-iso` GitHub
   Actions workflow (or any `x86_64-linux` host).
3. Flash to USB / mount via IPMI and boot the target server. Both operator SSH
   keys from `local/ssh-keys.nix` (`fangluo@MacBookPro`, `claw@claw.local`) are
   baked into `root` and `nixos`.
4. SSH into the installer and run `pve-hw-inspect` to dump `/dev/disk/by-id/*`,
   NIC names/drivers, and IOMMU groups + PCI IDs.
5. Update `proxmox/<node>.env` and `hosts/<node>/{hardware,networking,storage,passthrough}.nix`.
6. Install with `nixos-anywhere` (or `lib/install-vm.sh` with `DIRECT=1` or an
   explicit `BUILDER=...`) or directly with `disko` + `nixos-install`.
7. Enroll the node in NetBird (`netbird up`), update `infra-auth-sokoly/clients.nix`
   with the node's exact `https://<origin>:8006` redirect URI, and verify OIDC
   login against `auth-staging.sokoly.systems` before switching to production.

---

## 4. Off-AWS Backup Mirror for `auth.sokoly.systems`

Rauthy's primary host runs on AWS EC2 with client-side encrypted (`ENC_KEYS`)
daily S3 backups. To avoid single-cloud risk without introducing a fragile
2-node Raft quorum, `modules/auth-backup-mirror.nix` mirrors the S3 backup
bucket onto the hypervisor:

- Pulls via a **read-only** IAM user (`infra-auth-backup-mirror-<env>`:
  `s3:ListBucket` + `s3:GetObject` only — no write/delete access to AWS).
- Append-only by default (`deleteRemoved = false`) so S3 deletions cannot wipe
  the local mirror.
- Backups stay encrypted under Rauthy's `ENC_KEYS` (keep an offline copy of
  the operator `age` private key).
