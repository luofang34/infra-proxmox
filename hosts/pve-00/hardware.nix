{ lib, modulesPath, ... }:

{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  boot = {
    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = true;
    };

    initrd.availableKernelModules = [
      "nvme"
      "xhci_pci"
      "ahci"
      "usbhid"
      "sd_mod"
    ];
  };

  # UEFI ESP + LVM volume group `pve` with `root` ext4 LV and `data` thinpool
  # (matches Proxmox VE's `local-lvm` storage). Replace the placeholder device
  # with a real `/dev/disk/by-id/...` path from `pve-hw-inspect`.
  disko.devices = {
    disk.main = {
      type = "disk";
      device = "/dev/disk/by-id/REPLACE-AFTER-PVE-HW-INSPECT";
      content = {
        type = "gpt";
        partitions = {
          ESP = {
            size = "1G";
            type = "EF00";
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
              mountOptions = [ "umask=0077" ];
            };
          };
          pv = {
            size = "100%";
            content = {
              type = "lvm_pv";
              vg = "pve";
            };
          };
        };
      };
    };

    lvm_vg.pve = {
      type = "lvm_vg";
      lvs = {
        root = {
          size = "64G";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
          };
        };
        data = {
          size = "100%FREE";
          lvm_type = "thin-pool";
        };
      };
    };
  };

  warnings = lib.optional true "pve-00/hardware.nix: disko device is a placeholder — run pve-hw-inspect on the installer ISO and set /dev/disk/by-id/... before installing.";
}
