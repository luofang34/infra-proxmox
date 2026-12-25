# Live NixOS installer ISO for bootstrapping Proxmox-on-NixOS hypervisors.
#
# Built as `nix build .#installer-iso` (x86_64-linux).
# Bakes in:
#   - operator SSH public keys from local/ssh-keys.nix (root + nixos)
#   - VGA + serial console (ttyS0,115200n8)
#   - qemu-guest-agent for nested VM / Phase-0 testing
#   - cache.saumon.network/proxmox-nixos substituter
#   - disko, LVM/thinpool, RDMA/NFS, sops/age, and `pve-hw-inspect` helper
{
  inputs,
  lib,
  modulesPath,
  pkgs,
  ...
}:
let
  sshKeys = import ../local/ssh-keys.nix;

  hwInspect = pkgs.writeShellApplication {
    name = "pve-hw-inspect";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.ethtool
      pkgs.iproute2
      pkgs.pciutils
      pkgs.util-linux
    ];
    text = ''
      echo "=== Host / CPU ==="
      uname -a
      lscpu | grep -E 'Model name|Architecture|CPU\(s\)|Virtualization' || true

      echo ""
      echo "=== Block devices (/dev/disk/by-id) ==="
      ls -l /dev/disk/by-id/ 2>/dev/null | grep -v -- '-part[0-9]' || true

      echo ""
      echo "=== Network interfaces ==="
      ip -br link
      for dev in /sys/class/net/*; do
        name="$(basename "$dev")"
        [ "$name" = "lo" ] && continue
        echo "--- $name ---"
        ethtool -i "$name" 2>/dev/null | grep -E 'driver|version|bus-info' || true
      done

      echo ""
      echo "=== IOMMU groups & PCI devices ==="
      if [ -d /sys/kernel/iommu_groups ] && [ -n "$(ls -A /sys/kernel/iommu_groups 2>/dev/null)" ]; then
        while IFS= read -r g; do
          [ -n "$g" ] || continue
          echo "IOMMU Group $g:"
          for d in "/sys/kernel/iommu_groups/$g/devices/"*; do
            [ -e "$d" ] || continue
            bdf="$(basename "$d")"
            printf '  '
            lspci -nnD -s "$bdf"
          done
        done < <(find /sys/kernel/iommu_groups -maxdepth 1 -mindepth 1 -printf '%f\n' | sort -n)
      else
        echo "No IOMMU groups found (check BIOS VT-d / AMD-Vi and kernel params)."
        lspci -nnD
      fi
    '';
  };
in
{
  imports = [
    (modulesPath + "/installer/cd-dvd/installation-cd-minimal.nix")
  ];

  networking.hostName = "infra-proxmox-installer";

  boot = {
    kernelPackages = lib.mkForce pkgs.linuxPackages_latest;
    # zfs-kernel is marked broken on linuxPackages_latest in nixos-26.11;
    # Proxmox-on-NixOS targets ext4 + LVM thinpool, not ZFS root on the ISO.
    supportedFilesystems.zfs = lib.mkForce false;
    kernelParams = [
      "console=tty0"
      "console=ttyS0,115200n8"
    ];
  };

  image.baseName = lib.mkForce "infra-proxmox-installer";

  isoImage = {
    makeEfiBootable = true;
    makeUsbBootable = true;
  };

  services.qemuGuest.enable = true;

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
  };

  users.users = {
    root.openssh.authorizedKeys.keys = sshKeys;
    nixos.openssh.authorizedKeys.keys = sshKeys;
  };

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    extra-substituters = [ "https://cache.saumon.network/proxmox-nixos" ];
    extra-trusted-public-keys = [
      "proxmox-nixos:D9RYSWpQQC/msZUWphOY2I5RLH5Dd6yQcaHIuug7dWM="
    ];
  };

  environment.systemPackages = with pkgs; [
    age
    ethtool
    git
    gptfdisk
    htop
    hwInspect
    jq
    lvm2
    nfs-utils
    nvme-cli
    parted
    pciutils
    rdma-core
    smartmontools
    sops
    ssh-to-age
    thin-provisioning-tools
    tmux
    usbutils
    vim
    inputs.disko.packages.${pkgs.stdenv.hostPlatform.system}.disko
  ];

  system.stateVersion = "26.11";
}
