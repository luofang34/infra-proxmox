{ lib, modulesPath, ... }:

{
  # Boot + disk layout. This is the one part that CANNOT be copied from the
  # live node — converting to NixOS is a wipe-and-reinstall, so the disk
  # device and partition scheme are a deliberate decision made at cutover.
  # See runbooks/migration.md §disk-layout. Values below describe the live
  # target so the reinstall reproduces it; the device path is a placeholder.

  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  boot = {
    # Live node: UEFI boot.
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

  # Live layout to reproduce:
  #   - UEFI ESP (vfat)
  #   - LVM volume group `pve`
  #       - lv `root`  ext4  -> /
  #       - thinpool `data`   -> Proxmox local-lvm (guest disks)
  disko.devices = {
    disk.main = {
      type = "disk";
      device = "/dev/disk/by-id/REPLACE-ME";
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

  warnings = lib.optional true "yesod/hardware.nix: disk layout is a placeholder — choose the install disk and complete the disko config before cutover.";
}
