# Shared baseline for all Proxmox-on-NixOS hypervisor hosts in this repo.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.proxmox;
  authCfg = cfg.sokolyAuth;
  netCfg = cfg.networkIsolation;

  realm = if authCfg.environment == "production" then "sokoly" else "sokoly-staging";
  issuerUrl =
    if authCfg.environment == "production" then
      "https://auth.sokoly.systems/auth/v1/"
    else
      "https://auth-staging.sokoly.systems/auth/v1/";

  adminGroup = "proxmox-admin-${realm}";
  operatorGroup = "proxmox-operator-${realm}";
  auditorGroup = "proxmox-auditor-${realm}";

  tenantPoolGroup = t: "proxmox-pool-${t}-${realm}";

  tenantBridgeType = lib.types.submodule {
    options = {
      bridge = lib.mkOption {
        type = lib.types.str;
        example = "vmbr-t-alpha";
        description = "Bridge interface name for this isolated tenant network.";
      };
      cidr = lib.mkOption {
        type = lib.types.str;
        example = "10.90.10.0/24";
        description = "Guest subnet CIDR attached to this bridge.";
      };
      gateway = lib.mkOption {
        type = lib.types.str;
        example = "10.90.10.1/24";
        description = "Host bridge IP (CIDR) acting as default gateway for guests.";
      };
      uplink = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional physical uplink/VLAN interface enslaved to this bridge.";
      };
    };
  };

  tenantBridgeNames = lib.mapAttrsToList (_: t: t.bridge) netCfg.tenantBridges;
  tenantSet = lib.concatStringsSep ", " (map (b: ''"${b}"'') tenantBridgeNames);
  mgmtSet = lib.concatStringsSep ", " (map (i: ''"${i}"'') netCfg.mgmtInterfaces);
  tenantCidrs = lib.concatStringsSep ", " (lib.mapAttrsToList (_: t: t.cidr) netCfg.tenantBridges);
  hasTenantBridges = netCfg.tenantBridges != { };
in
{
  imports = [ ./auth-backup-mirror.nix ];

  options.local.proxmox = {
    sokolyAuth = {
      enable = lib.mkEnableOption "unified auth.sokoly.systems OIDC + 3-tier RBAC";
      environment = lib.mkOption {
        type = lib.types.enum [
          "staging"
          "production"
        ];
        default = "staging";
        description = "Selects auth-staging.sokoly.systems or auth.sokoly.systems.";
      };
      clientId = lib.mkOption {
        type = lib.types.str;
        default = "proxmox";
        description = "OIDC client ID registered in infra-auth-sokoly/clients.nix.";
      };
      clientKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Leave null for public PKCE (S256) client.";
      };
      tenants = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = ''
          Shared-server tenant names. Each creates a Proxmox pool `<t>`,
          group `proxmox-pool-<t>-<realm>`, and `PVEVMAdmin` ACL on `/pool/<t>`.
        '';
      };
    };

    networkIsolation = {
      enable = lib.mkEnableOption "host-level nftables isolation + optional NetBird overlay";
      enableNetbird = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable the NetBird client daemon (wt0 overlay).";
      };
      mgmtInterfaces = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "vmbr0"
          "wt0"
        ];
        description = "Interfaces permitted to reach host SSH (22) and Proxmox UI (8006).";
      };
      tenantBridges = lib.mkOption {
        type = lib.types.attrsOf tenantBridgeType;
        default = { };
        description = ''
          Isolated per-tenant guest bridges with NAT outbound and nftables
          blocking guest -> host mgmt and east-west tenant traffic.
        '';
      };
    };
  };

  config = lib.mkMerge [
    {
      # Override infra-common's retired 192.168.89.200:5000 cache so Nix calls
      # fetch prebuilt PVE closures directly from the upstream cache instead of
      # stalling on an unreachable LAN host.
      nix.settings = {
        extra-substituters = [ "https://cache.saumon.network/proxmox-nixos" ];
        extra-trusted-public-keys = [
          "proxmox-nixos:D9RYSWpQQC/msZUWphOY2I5RLH5Dd6yQcaHIuug7dWM="
        ];
      };

      local.users = {
        opSshKeys = import ../local/ssh-keys.nix;
        normalUsers.ops = {
          description = "Operator / deploy user";
          extraGroups = [ "wheel" ];
          shell = "zsh";
        };
      };

      # Needed for NFS storages (mount.nfs) and local-lvm thinpool activation.
      boot.supportedFilesystems = [ "nfs" ];
      services.lvm.boot.thin.enable = true;

      environment.systemPackages = with pkgs; [
        pciutils
        ethtool
        smartmontools
        nvme-cli
        lvm2
        thin-provisioning-tools
      ];

      warnings =
        lib.optional
          (
            config.users.users.root.hashedPasswordFile == null && config.users.users.root.hashedPassword == null
          )
          "${config.networking.hostName}: users.mutableUsers is false and no root password hash is set — SSH key login works, but break-glass root@pam Web UI login is locked until hashedPasswordFile (via sops-nix) is configured.";
    }

    (lib.mkIf authCfg.enable {
      services.proxmox-ve.accessControl = {
        oidcRealms.${realm} = {
          inherit issuerUrl;
          inherit (authCfg) clientId clientKeyFile;
          usernameClaim = "email";
          scopes = "openid email profile groups";
          prompt = "login";
          autocreate = true;
          groupsClaim = "groups";
          groupsAutocreate = false;
          groupsOverwrite = true;
          queryUserinfo = true;
          comment = "Sokoly Systems (${authCfg.environment}) — public PKCE, proxmox-* group gated";
        };

        groups = {
          ${adminGroup}.comment = "Full Proxmox administrators (${realm})";
          ${operatorGroup}.comment = "VM/storage operators (${realm})";
          ${auditorGroup}.comment = "Read-only auditors (${realm})";
        }
        // lib.listToAttrs (
          map (
            t: lib.nameValuePair (tenantPoolGroup t) { comment = "Tenant pool admin: ${t} (${realm})"; }
          ) authCfg.tenants
        );

        pools = lib.listToAttrs (
          map (t: lib.nameValuePair t { comment = "Tenant pool: ${t}"; }) authCfg.tenants
        );

        acls = [
          {
            path = "/";
            roles = [ "Administrator" ];
            groups = [ adminGroup ];
          }
          {
            path = "/vms";
            roles = [ "PVEVMAdmin" ];
            groups = [ operatorGroup ];
          }
          {
            path = "/storage";
            roles = [ "PVEDatastoreUser" ];
            groups = [ operatorGroup ];
          }
          {
            path = "/nodes";
            roles = [ "PVEAuditor" ];
            groups = [ operatorGroup ];
          }
          {
            path = "/";
            roles = [ "PVEAuditor" ];
            groups = [ auditorGroup ];
          }
        ]
        ++ map (t: {
          path = "/pool/${t}";
          roles = [ "PVEVMAdmin" ];
          groups = [ (tenantPoolGroup t) ];
        }) authCfg.tenants;
      };
    })

    (lib.mkIf netCfg.enable {
      # pve-firewall is disabled upstream in proxmox-nixos; enforce management
      # and tenant isolation with NixOS nftables instead of opening 8006/80/443/111
      # globally on all interfaces.
      services = {
        proxmox-ve = {
          openFirewall = false;
          bridges = lib.mkAfter tenantBridgeNames;
        };

        netbird.enable = netCfg.enableNetbird;
      };

      boot.kernel.sysctl = lib.mkIf hasTenantBridges {
        "net.ipv4.ip_forward" = 1;
      };

      networking.nftables = {
        enable = true;
        tables.proxmox-isolation = {
          family = "inet";
          content = ''
            chain input {
              type filter hook input priority filter; policy drop;

              iifname "lo" accept
              ct state established,related accept
              ct state invalid drop

              # ICMP / ICMPv6 for diagnostics and PMTU discovery.
              ip protocol icmp accept
              ip6 nexthdr icmpv6 accept

              # Allow SSH and Proxmox Web UI ONLY on management / NetBird interfaces.
              ${lib.optionalString (netCfg.mgmtInterfaces != [ ]) ''
                iifname { ${mgmtSet} } tcp dport { 22, 8006 } accept
              ''}
              ${lib.optionalString hasTenantBridges ''
                # Guests on tenant bridges may use DHCP/DNS only if hosted locally;
                # host management ports (:22, :8006) are explicitly blocked.
                iifname { ${tenantSet} } udp dport { 53, 67 } accept
                iifname { ${tenantSet} } tcp dport 53 accept
                iifname { ${tenantSet} } tcp dport { 22, 8006 } drop
              ''}
            }

            chain forward {
              type filter hook forward priority filter; policy drop;

              ct state established,related accept
              ct state invalid drop

              ${lib.optionalString hasTenantBridges ''
                # Block east-west traffic between tenant bridges.
                iifname { ${tenantSet} } oifname { ${tenantSet} } drop

                # Block tenant-initiated traffic into the NetBird overlay.
                iifname { ${tenantSet} } oifname "wt0" drop

                # Allow tenant guests outbound to the WAN/management bridge via NAT.
                iifname { ${tenantSet} } oifname { ${mgmtSet} } accept
              ''}
            }

            chain output {
              type filter hook output priority filter; policy accept;
            }
          '';
        };

        tables.proxmox-nat = lib.mkIf hasTenantBridges {
          family = "ip";
          content = ''
            chain postrouting {
              type nat hook postrouting priority srcnat; policy accept;
              ip saddr { ${tenantCidrs} } oifname != { ${tenantSet} } masquerade
            }
          '';
        };
      };

      # Disable legacy iptables-based NixOS firewall when nftables owns policy.
      networking.firewall.enable = false;

      systemd.network.netdevs = lib.mapAttrs' (
        name: t:
        lib.nameValuePair "50-tenant-${name}" {
          netdevConfig = {
            Name = t.bridge;
            Kind = "bridge";
          };
        }
      ) netCfg.tenantBridges;

      systemd.network.networks = lib.mkMerge (
        lib.mapAttrsToList (
          name: t:
          {
            "50-tenant-${name}" = {
              matchConfig.Name = t.bridge;
              address = [ t.gateway ];
              networkConfig = {
                IPv6AcceptRA = false;
              };
            };
          }
          // lib.optionalAttrs (t.uplink != null) {
            "49-tenant-${name}-uplink" = {
              matchConfig.Name = t.uplink;
              networkConfig.Bridge = t.bridge;
            };
          }
        ) netCfg.tenantBridges
      );
    })
  ];
}
