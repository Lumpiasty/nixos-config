{
  description = "NixOS flake";

  nixConfig = {
    extra-substituters = [
      "https://claude-code.cachix.org"
      "https://cache.lantian.pub/lantian"
      "https://pkgs.aurorasilicon.org/nixos-aurora/cache"
    ];
    extra-trusted-public-keys = [
      "claude-code.cachix.org-1:YeXf2aNu7UTX8Vwrze0za1WEDS+4DuI2kVeWEE4fsRk="
      "lantian:WVGO7vsRMSEN+h7Lp7kv6SAmrkEXgUGbbXm7jMDjBuQ="
      "aurora-nixos-1:ZxmPNEWsrzgXai+W+dlTE8cachb1xaatfXKK8X8go14="
    ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-flatpak.url = "github:gmodena/nix-flatpak/?ref=latest";
    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.1.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    claude-code = {
      url = "github:sadjow/claude-code-nix/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-sweep = {
      url = "github:jzbor/nix-sweep/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    acer-wmi-ext = {
      url = "github:Lumpiasty/acer-wmi-ext/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-cachyos-kernel.url = "github:xddxdd/nix-cachyos-kernel";
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    homebrew = {
      url = "github:koalalorenzo/home-manager-brew";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Aurora Silicon's Apple Silicon stack (kernel, Mesa, audio, Stage 2) for
    # m1, see hosts/nixos/m1.nix and modules/hardware/aurora.nix, and through
    # it nixos-apple-silicon, which it builds on. Not following our nixpkgs, so
    # its binary cache matches.
    aurora.url = "github:aurora-silicon/nixos-aurora/channel-testing";
    # PrismLauncher component metadata: used only to detect when its LWJGL
    # 3.4.3-mojang-2.15.0.3 arm64 workaround (see overlays/pkgs.nix) is fixed.
    prismlauncher-meta = {
      url = "github:PrismLauncher/meta/main";
      flake = false;
    };
  };
  
  outputs = { self, nix-darwin, ... }@inputs:
    let
      # Overlays, in application order: common to every system, then the
      # NixOS-only ones (see mkNixosSystem), then our own packages.
      commonOverlays = [ inputs.claude-code.overlays.default ];
      localOverlays = import ./overlays/pkgs.nix { inherit (inputs) prismlauncher-meta; };

      # The platform comes from each host (nixpkgs.hostPlatform, set by the
      # CPU modules or the host itself).
      mkNixosSystem = hardwareConfig: hostConfig: inputs.nixpkgs.lib.nixosSystem {
        specialArgs = {
          inherit (inputs) nix-flatpak plasma-manager acer-wmi-ext nix-cachyos-kernel aurora;
        };
        modules = [
          {
            nixpkgs.overlays = commonOverlays ++ [
              inputs.acer-wmi-ext.overlays.default
              inputs.nix-cachyos-kernel.overlays.pinned
            ] ++ localOverlays;
          }
          inputs.lanzaboote.nixosModules.lanzaboote
          hardwareConfig
          inputs.home-manager.nixosModules.home-manager
          inputs.nix-sweep.nixosModules.default
          ./modules
          hostConfig
        ];
      };
    in
    {
      nixosConfigurations = {
        acer = mkNixosSystem {} ./hosts/nixos/acer.nix;
        gaming-pc = mkNixosSystem {} ./hosts/nixos/gaming-pc.nix;
        m1 = mkNixosSystem {
          imports = [
            # nixos-apple-silicon as pinned by Aurora (its docs do the same),
            # not our own input: Aurora's modules are tested against that one
            inputs.aurora.inputs.apple-silicon.nixosModules.apple-silicon-support
            # Aurora's hardware modules; configured in modules/hardware/aurora.nix
            inputs.aurora.nixosModules.hardware
            # Writes Aurora's Stage 2 to the ESP on every bootloader install,
            # checked (nixos-aurora docs/updates.md). The Asahi installer's
            # Stage 1 is too old for aura's trial-then-commit, so the new
            # m1n1/boot.bin replaces the old one directly (kept as boot.bin.old).
            inputs.aurora.nixosModules.installed
            # Reusable Aurora/Apple Silicon configuration; kept out of
            # modules/default.nix because it needs Aurora's options above
            ./modules/hardware/aurora.nix
          ];
        } ./hosts/nixos/m1.nix;
      };
      darwinConfigurations."MacBook-Pro-Macbook" = nix-darwin.lib.darwinSystem {
        modules = [
          ((import ./hosts/darwin/macbook.nix) self)
          inputs.home-manager.darwinModules.home-manager
          {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.verbose = true;
              home-manager.users.macbookpro = { ... }: {
                imports = [
                  ./home-modules
                  ./users/user/home.nix
                  inputs.homebrew.homeManagerModules.default
                ];
                lumpiastyHome.macos = true;
              };
              nixpkgs.overlays = commonOverlays ++ localOverlays;
          }
        ];
      };
    };
}
