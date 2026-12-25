# Migrating yesod to Proxmox-on-NixOS

Plan for converting the `yesod` hypervisor from stock Proxmox VE 9.1.1 to a
declarative Proxmox-on-NixOS deployment built from this repo. **No deployment
has happened — this is the plan.**

## Why / why not

**For:** the host's networking, kernel/IOMMU params, storage, and PCI
passthrough become declarative, version-controlled, CI-gated, and
rollback-able — the same discipline as the rest of the fleet. The
self-healing `pci-mapping` module removes the `iommugroup does not match`
class of breakage outright.

**Against (read first):** `proxmox-nixos` is **upstream-experimental, not
advised for production**. yesod hosts the production `auth-00` guest plus
other running workloads. Cluster/HA/Ceph are not production-ready upstream
(yesod is single-node, so N/A). This is a **wipe-and-reinstall**, not an
in-place convert.

## Version alignment (checked)

| Component | Live yesod | proxmox-nixos fork builds |
|---|---|---|
| pve-manager | 9.1.1 | 9.1.6 |
| pve-qemu | 10.1.2 (VM `creation-qemu`) | 10.1.2 |

Same major; qemu matches. Good.

## Phases

### Phase 0 — De-risk on a throwaway box (do NOT touch yesod)
1. Fork `SaumonNet/proxmox-nixos` → `luofang34/proxmox-nixos`; push the
   `pci-mapping` module branch.
2. Stand up `infra-proxmox#yesod` on a spare machine / nested VM.
3. Reproduce the hard parts there and confirm they come up:
   - Linux bridge `vmbr0` at MTU 9000
   - one NFS-over-RDMA mount to alexandria (needs `rpcrdma` + IPoIB)
   - **one SR-IOV VF passthrough + the pci-mapping self-heal** (reboot, force
     a group renumber, confirm `qm start` still works)
   - GPU vfio bind/handoff
   **Gate:** if SR-IOV / IPoIB-RDMA / GPU don't work under the fork's kernel,
   stop — the migration isn't viable yet.

### Phase 1 — Encode reality (done in this repo)
- `hosts/yesod/{networking,storage,passthrough}.nix` already carry the live
  values. Remaining decisions are flagged with `warnings`:
  - **networking:** the IPoIB interface/address on the 192.168.77.0/24 fabric
  - **hardware:** the install disk + disko layout (UEFI ESP + LVM `pve` with
    `root` ext4 lv and `data` thinpool)
- `nix build .#nixosConfigurations.yesod.config.system.build.toplevel` (build
  only, never switch).

### Phase 2 — Full backup (mandatory gate)
- `vzdump` **every** VM and CT to alexandria NFS. Guests already on NFS
  survive a host reinstall; `local-lvm` guests do **not** — back those up
  explicitly.
- Export `/etc/pve` (mappings, storage, firewall, user.cfg).
- Restore at least one guest on the Phase-0 box to prove the backups.

### Phase 3 — Cutover (maintenance window)
1. Reinstall yesod → NixOS, deploy `infra-proxmox#yesod`.
2. Storage + mappings install via their oneshots; verify `pvesm status` and
   `pvesh get /cluster/mapping/pci`.
3. `qmrestore` guests. Bring up `auth-00` **last and deliberately** — it is
   the break-glass-sensitive host.

### Phase 4 — Guardrails
- Pin the `proxmox-nixos` flake input; use the upstream binary cache
  (`cache.saumon.network/proxmox-nixos`).
- Rollback = reinstall-from-backup (document the exact steps in
  `rollback.md`).
- Keep the pci-mapping VM test as the regression guard for the original bug.

## Known drift to reconcile during Phase 1

`infra-auth/proxmox/auth-00.env` declares `IB_VF_MAPPING="mellanox-ib-auth-prod"`
(a dedicated single-VF mapping), but the live `pci.cfg` has no such mapping —
`auth-00` actually passes through the shared `mellanox-ib` pool. Decide which
is intended and make the declarative config match before cutover.
