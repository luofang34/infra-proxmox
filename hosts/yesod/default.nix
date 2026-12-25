{
  env,
  hostName,
  ...
}:

{
  # yesod — Proxmox VE hypervisor node.
  #
  # ⚠️ proxmox-nixos is upstream-experimental and this host carries the
  # production auth-00 guest plus other running workloads. This config is
  # NOT a drop-in convert of the live box: cutover is a wipe-and-reinstall
  # gated on a full guest backup. See runbooks/migration.md.
  #
  # Concern split:
  #   networking.nix   — LAN bridge (vmbr0) + IPoIB fabric, MTU 9000
  #   storage.nix      — local / local-lvm / alexandria NFS-over-RDMA
  #   passthrough.nix  — IOMMU + vfio + SR-IOV + the declarative PCI mappings
  #   hardware.nix     — boot + disk layout (decision point for reinstall)

  imports = [
    ../../modules/host-common.nix
    ./hardware.nix
    ./networking.nix
    ./storage.nix
    ./passthrough.nix
  ];

  networking.hostName = hostName;
  system.stateVersion = "26.11";

  services.proxmox-ve = {
    enable = true;
    # Address other nodes / the admin reach this host on; written to /etc/hosts.
    ipAddress = builtins.head (builtins.split "/" env.MGMT_IP);
  };
}
