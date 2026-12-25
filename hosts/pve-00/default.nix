{
  env,
  hostName,
  ...
}:
{
  # Template configuration for a new Proxmox-on-NixOS hypervisor node.
  #
  # Bootstrap workflow:
  #   1. Boot the installer ISO (`nix build .#installer-iso`).
  #   2. SSH in (root / nixos) and run `pve-hw-inspect`.
  #   3. Fill in hardware.nix (disko device), networking.nix (uplink NIC),
  #      passthrough.nix (IOMMU + PCI mappings), and proxmox/pve-00.env.
  #   4. Install via nixos-anywhere or nixos-install.
  #   5. Enroll this host in NetBird and update infra-auth-sokoly/clients.nix
  #      with the node's exact https://<origin>:8006 redirect URI.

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
    ipAddress = builtins.head (builtins.split "/" env.MGMT_IP);
  };

  # Unified auth.sokoly.systems OIDC + 3-tier RBAC.
  # Switch `environment` to "production" once auth-prod is live.
  local.proxmox.sokolyAuth = {
    enable = true;
    environment = "staging";
    tenants = [ ];
  };

  # Host-level nftables isolation + NetBird overlay (no dedicated router needed
  # on Day 1; pve-firewall is disabled upstream in proxmox-nixos).
  local.proxmox.networkIsolation = {
    enable = true;
    enableNetbird = true;
    mgmtInterfaces = [
      "vmbr0"
      "wt0"
    ];
    tenantBridges = { };
  };
}
