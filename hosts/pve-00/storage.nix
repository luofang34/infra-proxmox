{
  config,
  lib,
  pkgs,
  ...
}:

let
  # `/etc/pve` is pmxcfs (FUSE, writable only after pve-cluster starts).
  storageCfg = pkgs.writeText "storage.cfg" ''
    dir: local
    	path /var/lib/vz
    	content iso,vztmpl,import,backup

    lvmthin: local-lvm
    	thinpool data
    	vgname pve
    	content rootdir,images
  '';
in
{
  systemd.services.pve-storage-sync = {
    description = "Install Proxmox storage.cfg";
    wantedBy = [ "multi-user.target" ];
    after = [ "pve-cluster.service" ];
    requires = [ "pve-cluster.service" ];
    before = [
      "pve-storage.target"
      "pve-guests.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "install-storage-cfg" ''
        set -eu
        mkdir -p /etc/pve
        # Write via temp file + mv (avoid install/chmod quirks on pmxcfs FUSE).
        ${pkgs.coreutils}/bin/cat ${storageCfg} > /etc/pve/.storage.cfg.tmp
        ${pkgs.coreutils}/bin/mv -f /etc/pve/.storage.cfg.tmp /etc/pve/storage.cfg
      '';
    };
  };

  warnings = lib.optional (
    !config.services.proxmox-ve.enable
  ) "pve-00/storage.nix imported without proxmox-ve enabled.";
}
