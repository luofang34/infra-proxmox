_:

{
  # Clean IOMMU + VFIO skeleton for the new node.
  # Run `pve-hw-inspect` from the installer ISO and fill in:
  #   - CPU IOMMU kernel param (`intel_iommu=on` or `amd_iommu=on`)
  #   - any SR-IOV modprobe / vfio-pci IDs
  #   - services.proxmox-ve.pciMappings (path-keyed; iommugroup resolves live)

  boot = {
    kernelParams = [ "iommu=pt" ];
    blacklistedKernelModules = [
      "nouveau"
      "nvidiafb"
    ];
    kernelModules = [
      "vfio_pci"
      "vfio_iommu_type1"
    ];
  };

  services.proxmox-ve.pciMappings = {
    # Example (replace with real paths/ids from `pve-hw-inspect`):
    # gpu-0 = {
    #   description = "Primary GPU passthrough";
    #   devices = [
    #     { path = "0000:01:00.0"; id = "10de:2684"; subsystemId = "1043:88e6"; }
    #   ];
    # };
  };
}
