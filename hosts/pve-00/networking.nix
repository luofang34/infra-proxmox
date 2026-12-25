{ env, lib, ... }:

let
  # Replace after running `pve-hw-inspect` on the installer ISO.
  uplink = "enp1s0";
  nameservers = lib.splitString " " (env.NAMESERVERS or "1.1.1.1 8.8.8.8");
in
{
  # Expose vmbr0 in the Proxmox Web UI; OS-level config lives below.
  services.proxmox-ve.bridges = [ "vmbr0" ];

  networking = {
    useDHCP = false;
    useNetworkd = true;
  };

  systemd.network = {
    enable = true;

    netdevs."20-vmbr0" = {
      netdevConfig = {
        Name = "vmbr0";
        Kind = "bridge";
      };
    };

    networks = {
      "30-${uplink}" = {
        matchConfig.Name = uplink;
        networkConfig.Bridge = "vmbr0";
      };

      "40-vmbr0" = {
        matchConfig.Name = "vmbr0";
        address = [ env.MGMT_IP ];
        routes = [ { Gateway = env.GATEWAY; } ];
        networkConfig = {
          DNS = nameservers;
          IPv6AcceptRA = false;
        };
      };
    };
  };

  warnings = lib.optional true "pve-00/networking.nix: uplink '${uplink}' and MGMT_IP '${env.MGMT_IP}' are placeholders — verify with pve-hw-inspect before installing.";
}
