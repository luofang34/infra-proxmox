{
  description = "infra-proxmox: Proxmox-on-NixOS hypervisor deployment (host configs, installer ISO, VM lifecycle, OIDC)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    # Public reusable hypervisor modules (our fork of SaumonNet/proxmox-nixos
    # with self-healing pci-mapping and declarative access-control).
    # Do NOT override its nixpkgs-stable input — cache.saumon.network/proxmox-nixos
    # only matches upstream's pinned release.
    proxmox-nixos.url = "github:luofang34/proxmox-nixos";

    infra-common = {
      url = "github:luofang34/nixos-infra-common";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      proxmox-nixos,
      infra-common,
      sops-nix,
      disko,
      ...
    }:
    let
      hostSystem = "x86_64-linux";
      supportedSystems = [
        "x86_64-linux"
        "aarch64-darwin"
      ];
      forEachSystem =
        f: nixpkgs.lib.genAttrs supportedSystems (system: f nixpkgs.legacyPackages.${system});

      # Only load proxmox/<name>.env files that have a matching hosts/<name>/default.nix
      # so non-host env files (e.g. proxmox/oidc-*.env) never break flake eval.
      envDir = ./proxmox;
      hostEnvFiles = nixpkgs.lib.filter (
        n:
        nixpkgs.lib.hasSuffix ".env" n
        && (
          let
            env = infra-common.lib.parseShellEnv (envDir + "/${n}");
            name = env.NAME or "";
          in
          name != "" && builtins.pathExists (./hosts + "/${name}/default.nix")
        )
      ) (builtins.attrNames (builtins.readDir envDir));

      mkHost =
        envFile:
        let
          env = infra-common.lib.parseShellEnv (envDir + "/${envFile}");
          hostName = env.NAME;
        in
        nixpkgs.lib.nameValuePair hostName (
          nixpkgs.lib.nixosSystem {
            system = hostSystem;
            specialArgs = { inherit inputs env hostName; };
            modules = [
              sops-nix.nixosModules.sops
              disko.nixosModules.disko
              proxmox-nixos.nixosModules.proxmox-ve
              infra-common.nixosModules.base
              infra-common.nixosModules.shell
              infra-common.nixosModules.time
              infra-common.nixosModules.users
              { nixpkgs.overlays = [ proxmox-nixos.overlays.${hostSystem} ]; }
              (./hosts + "/${hostName}/default.nix")
            ];
          }
        );

      installer = nixpkgs.lib.nixosSystem {
        system = hostSystem;
        specialArgs = { inherit inputs; };
        modules = [ ./modules/installer.nix ];
      };
    in
    {
      formatter = forEachSystem (pkgs: pkgs.nixfmt);

      nixosConfigurations = (builtins.listToAttrs (map mkHost hostEnvFiles)) // {
        inherit installer;
      };

      packages.${hostSystem}.installer-iso = installer.config.system.build.isoImage;

      checks = forEachSystem (pkgs: {
        fmt = pkgs.runCommand "fmt-check" { src = self; } ''
          cp -r "$src" ./repo
          chmod -R +w ./repo
          cd ./repo
          ${pkgs.nixfmt}/bin/nixfmt --check $(find . -name '*.nix' -not -path './.git/*' -not -path './result*')
          touch "$out"
        '';

        deadnix = pkgs.runCommand "deadnix-check" { src = self; } ''
          ${pkgs.deadnix}/bin/deadnix --fail "$src"
          touch "$out"
        '';

        statix = pkgs.runCommand "statix-check" { src = self; } ''
          ${pkgs.statix}/bin/statix check "$src"
          touch "$out"
        '';

        shellcheck = pkgs.runCommand "shellcheck-check" { src = self; } ''
          cd "$src"
          ${pkgs.shellcheck}/bin/shellcheck -x lib/*.sh
          touch "$out"
        '';
      });

      devShells = forEachSystem (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.nix
            pkgs.git
            pkgs.nixfmt
            pkgs.deadnix
            pkgs.statix
            pkgs.sops
            pkgs.shellcheck
            pkgs.jq
          ];
        };
      });
    };
}
