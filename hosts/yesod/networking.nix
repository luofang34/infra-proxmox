{ env, lib, ... }:

let
  # The physical Ethernet/IB port carrying both the LAN bridge and the
  # jumbo-frame fabric. proxmox-nixos' bridges option is cosmetic (web-UI
  # visibility only) — OS-level networking is declared here.
  uplink = "enp65s0d1";
  mtu = 9000;
  nameservers = lib.splitString " " (env.NAMESERVERS or "1.1.1.1 8.8.8.8");
in
{
  # Make the bridge show up in the Proxmox web UI device list.
  services.proxmox-ve.bridges = [ "vmbr0" ];

  networking = {
    useDHCP = false;
    # Proxmox manages /etc/network/interfaces with ifupdown2 on the live
    # box; under NixOS we drive the same topology through systemd-networkd
    # so it is declarative and reproducible.
    useNetworkd = true;
  };

  systemd.network = {
    enable = true;

    netdevs."20-vmbr0" = {
      netdevConfig = {
        Name = "vmbr0";
        Kind = "bridge";
        MTUBytes = toString mtu;
      };
    };

    networks = {
      "30-${uplink}" = {
        matchConfig.Name = uplink;
        networkConfig.Bridge = "vmbr0";
        linkConfig.MTUBytes = toString mtu;
      };

      "40-vmbr0" = {
        matchConfig.Name = "vmbr0";
        address = [ env.MGMT_IP ];
        routes = [ { Gateway = env.GATEWAY; } ];
        networkConfig = {
          DNS = nameservers;
          # Jumbo frames end-to-end for the storage/IB path.
          IPv6AcceptRA = false;
        };
        linkConfig.MTUBytes = toString mtu;
      };
    };
  };

  # The 192.168.77.0/24 IB fabric (alexandria NFS-over-RDMA, Postgres) is
  # reached over IPoIB on the host. The exact IPoIB interface/address is a
  # reinstall decision — see runbooks/migration.md §networking. Placeholder
  # left explicit rather than guessed.
  warnings = lib.optional true "yesod/networking.nix: IPoIB fabric (192.168.77.0/24) not yet declared — fill in before cutover.";
}
