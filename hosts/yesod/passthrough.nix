_:

{
  # IOMMU + vfio + SR-IOV, declarative. Captured from the live node's
  # /proc/cmdline and /etc/modprobe.d.

  boot = {
    # AMD EPYC 7773X. iommu=pt keeps native performance for host-owned
    # devices while still isolating passed-through ones.
    kernelParams = [
      "amd_iommu=on"
      "iommu=pt"
    ];

    # Mellanox ConnectX SR-IOV: 8+8 VFs (IB port 1, Eth port 2). The VFs
    # (15b3:1004) are bound to vfio-pci for passthrough; the PF stays on the
    # host. softdep guarantees vfio-pci loads before mlx4_core claims them.
    extraModprobeConfig = ''
      options mlx4_core num_vfs=8,8,0 port_type_array=1,2 probe_vf=8,8,0 log_num_mgm_entry_size=-7
      softdep mlx4_core pre: vfio-pci
      options vfio-pci ids=15b3:1004
    '';

    # RTX 4090 default-owns the host NVIDIA driver; nouveau/nvidiafb out of
    # the way. GPU handoff to a guest is an explicit per-VM vfio bind, not a
    # blanket host blacklist — matches the live policy note.
    blacklistedKernelModules = [
      "nouveau"
      "nvidiafb"
    ];
    kernelModules = [
      "vfio_pci"
      "vfio_iommu_type1"
    ];
  };

  # Declarative PCI resource mappings. iommugroup is resolved live at boot by
  # the fork's pci-mapping module — the renumbering that broke `qm start 110`
  # (group 71 -> 69) self-heals here instead of failing validation.
  #
  # Paths/ids captured from the live mellanox-ib / mellanox-eth / nvidia
  # mappings. The auth-00 guest references mapping=mellanox-ib.
  services.proxmox-ve.pciMappings = {
    mellanox-ib.devices =
      map
        (p: {
          path = p;
          id = "15b3:1004";
          subsystemId = "15b3:61b0";
        })
        [
          "0000:41:00.1"
          "0000:41:00.2"
          "0000:41:00.3"
          "0000:41:00.4"
          "0000:41:00.5"
          "0000:41:00.6"
          "0000:41:00.7"
          "0000:41:01.0"
        ];

    mellanox-eth.devices =
      map
        (p: {
          path = p;
          id = "15b3:1004";
          subsystemId = "15b3:61b0";
        })
        [
          "0000:41:01.1"
          "0000:41:01.2"
          "0000:41:01.3"
          "0000:41:01.4"
          "0000:41:01.5"
          "0000:41:01.6"
          "0000:41:01.7"
          "0000:41:02.0"
        ];

    nvidia-rtx-4090.devices =
      map
        (p: {
          path = p;
          id = "10de:2684";
          subsystemId = "1043:88e6";
        })
        [
          "0000:01:00.0"
          "0000:02:00.0"
        ];
  };
}
