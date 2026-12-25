{
  config,
  lib,
  pkgs,
  ...
}:

let
  # Captured verbatim from the live node. `/etc/pve` is pmxcfs (a fuse mount
  # only writable once pve-cluster is up), so storage.cfg cannot be an
  # environment.etc entry — it is installed by a oneshot ordered after the
  # cluster service, the same way pci mappings are.
  #
  # NFS exports live on the alexandria box (192.168.77.112) and are mounted
  # over RDMA on the IB fabric — the host therefore needs the rdma + NFS
  # client stack below.
  storageCfg = pkgs.writeText "storage.cfg" ''
    dir: local
    	path /var/lib/vz
    	content iso,vztmpl,import,backup

    lvmthin: local-lvm
    	thinpool data
    	vgname pve
    	content rootdir,images

    nfs: alexandria-xenia
    	export /mnt/pool-seshat-alexandria-eternal/ds-xenia
    	path /mnt/pve/alexandria-xenia
    	server 192.168.77.112
    	content iso,backup,rootdir,vztmpl,import,snippets,images
    	options rdma,port=20049,rsize=1048576,wsize=1048576,nfsvers=4.2,noatime,nodiratime,async

    nfs: alexandria-acheron
    	export /mnt/pool-seshat-alexandria-eternal/ds-acheron
    	path /mnt/pve/alexandria-acheron
    	server 192.168.77.112
    	content snippets,import,vztmpl,backup,iso
    	options rdma,port=20049,rsize=1048576,wsize=1048576,nfsvers=4.2,noatime,nodiratime,async

    nfs: alexandria-ephemeris
    	export /mnt/pool-seshat-alexandria-eternal/ds-ephemeris
    	path /mnt/pve/alexandria-ephemeris
    	server 192.168.77.112
    	content iso,backup,rootdir,vztmpl,import,snippets,images
    	options rdma,port=20049,rsize=1048576,wsize=1048576,nfsvers=4.2,noatime,nodiratime,async

    nfs: alexandria-mnemosyne
    	export /mnt/pool-seshat-alexandria-eternal/ds-mnemosyne
    	path /mnt/pve/alexandria-mnemosyne
    	server 192.168.77.112
    	content snippets,import,vztmpl,backup,iso,rootdir,images
    	options rdma,port=20049,rsize=1048576,wsize=1048576,nfsvers=4.2,noatime,nodiratime,async
  '';
in
{
  # RDMA + NFS client stack for the alexandria mounts.
  services.rpcbind.enable = true;
  boot.kernelModules = [
    "rpcrdma"
    "ib_ipoib"
  ];
  environment.systemPackages = [
    pkgs.nfs-utils
    pkgs.rdma-core
  ];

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

  warnings =
    lib.optional (!config.services.proxmox-ve.enable)
      "yesod/storage.nix imported without proxmox-ve enabled — storage.cfg sync will run against a non-PVE /etc/pve.";
}
