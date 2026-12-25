# PCI mapping self-heal

## The failure

```
# qm start 110
PCI device mapping invalid (hardware probably changed): 'iommugroup' does not match for 'mellanox-ib' (69 != 71)
```

Proxmox stores a snapshot `iommugroup=` in each entry of
`/etc/pve/mapping/pci.cfg` and validates it on `qm start`. A kernel or
firmware update can re-enumerate IOMMU groups: the **PCI paths stay stable**
but the **group numbers shift** (on yesod the whole range shifted by −2). The
stored value is now stale and the guest refuses to start.

## Fix today (stock PVE, no migration)

`lib/resync-pci-mapping.sh` rewrites every `iommugroup=` to the group its
`path=` currently resolves to under `/sys/bus/pci/devices/<path>/iommu_group`.

```sh
# inspect drift without changing anything
./lib/resync-pci-mapping.sh --check

# fix in place (keeps pci.cfg.bak)
./lib/resync-pci-mapping.sh
```

Install the optional oneshot unit documented at the bottom of the script so
it runs on every boot, after `pve-cluster` and before `pve-guests` — drift
then never reaches a `qm start`.

## Fix under NixOS (the durable form)

The fork's `services.proxmox-ve.pciMappings` option (module
`modules/proxmox-ve/pci-mapping.nix`) renders `pci.cfg` from a declarative
device list, resolving `iommugroup` **live at boot** instead of baking it
into the Nix store. yesod's mappings are declared in
`hosts/yesod/passthrough.nix`. Re-enumeration self-heals on the next
activation; nothing is hand-edited.

## Why path-keyed, not group-keyed

The IOMMU group is an artifact of enumeration order and PCIe topology — it is
*derived* from where the device sits, not an identity. The
domain:bus:device.function path is the stable identity. Keying on the path
and deriving the group is the only formulation that survives re-enumeration.
