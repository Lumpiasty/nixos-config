{ config, lib, pkgs, nix-cachyos-kernel, aurora, ... }:

# Apple M1 MacBook running NixOS via nixos-apple-silicon (Asahi).
# Boot chain: m1n1 -> U-Boot -> systemd-boot (ESP created by the Asahi installer).
# Root on natively encrypted ZFS, like acer.
let
  # Upstream ZFS often lags behind the Asahi kernel version, so build CachyOS's
  # ZFS fork (which tracks the newest kernels) against the kernel.
  # The nix-cachyos-kernel flake only exposes x86_64-linux outputs, so we call
  # its zfs-cachyos expression directly instead of using cachyosKernels.
  withZfs = kernelPackages: kernelPackages.extend (final: prev: {
    zfs_cachyos = final.callPackage "${nix-cachyos-kernel}/zfs-cachyos" {
      # the package only uses inputs.nixpkgs to locate zfs/generic.nix
      inputs.nixpkgs.outPath = pkgs.path;
      variant = "linux-cachyos";
    };
  });
in
{
  # Identity
  networking.hostName = "m1";
  # Generate a new one before install: head -c4 /dev/urandom | od -A none -t x4
  networking.hostId = "eee4fa71";

  nixpkgs.hostPlatform = "aarch64-linux";

  # Hardware
  hardware.asahi.enable = true;
  # Firmware is loaded at boot time from the ESP (no peripheralFirmwareDirectory needed).
  hardware.bluetooth.enable = true;

  # Bootloader.
  boot.loader.systemd-boot.enable = true;
  # U-Boot's UEFI can't persist EFI variables
  boot.loader.efi.canTouchEfiVariables = false;
  # Asahi installer's ESP is ~500MB, keep it from filling with kernels+initrds
  boot.loader.systemd-boot.configurationLimit = 5;
  boot.initrd.compressor = "zstd";
  boot.initrd.compressorArgs = [ "-19" "-T0" ];

  # Kernel + ZFS (see withZfs above)
  boot.kernelPackages = lib.mkOverride 90 (withZfs
    (config.hardware.asahi.pkgs.linux-asahi.override {
      _kernelPatches = config.boot.kernelPatches;
    }));
  boot.supportedFilesystems.zfs = true;
  boot.zfs.package = config.boot.kernelPackages.zfs_cachyos;
  # Prompt for the pool passphrase in initrd
  boot.zfs.requestEncryptionCredentials = true;

  # Aurora's binary cache (kernel, Mesa) for the aurora specialisation below.
  # Set in the base system, since builds use the running system's nix config.
  nix.settings.extra-substituters = [ "https://pkgs.aurorasilicon.org/nixos-aurora/cache" ];
  nix.settings.extra-trusted-public-keys = [
    (lib.removeSuffix "\n" (builtins.readFile "${aurora}/keys/cache.pub"))
  ];

  # Second boot entry: Aurora Silicon's kernel (github:aurora-silicon/nixos-aurora)
  # with per-process page sizes: 4K userspace (FEX, x86 games) on the 16K kernel,
  # without muvm and with the GPU. Start 4K process trees with
  # `userpages 4k COMMAND...`, e.g. `userpages 4k FEXBash`; `userpages --status`.
  # Experimental. The default entry stays the Asahi system, which also installs
  # the boot chain: m1n1/U-Boot on the ESP keep the Asahi kernel's device trees,
  # so this boots Aurora's kernel against Asahi DTs.
  # Only Aurora's kernel (+ userpages, user4k=on) and Mesa are taken; audio,
  # firmware handling and platform tools stay nixos-apple-silicon's.
  specialisation.aurora.configuration = { config, ... }:
  let
    kernel = config.aurora.hardware.packages.kernel;
    # Aurora boots through GRUB and its kernel's `features` lack efiBootStub,
    # which systemd-boot asserts on; the kernel itself is built with the stub.
    auroraKernel =
      assert lib.assertMsg ((kernel.config.CONFIG_EFI_STUB or "n") == "y")
        "Aurora kernel lacks CONFIG_EFI_STUB, systemd-boot can't start it";
      kernel // { features = (kernel.features or { }) // { efiBootStub = true; }; };
  in {
    imports = [ aurora.nixosModules.hardware ];
    aurora.hardware = {
      substituter.enable = false; # configured in the base system above
      kernel.enable = true;
      graphics.enable = true;
      audio.enable = false;
      firmware.enable = false;
      platform.enable = false;
    };
    # Aurora's kernel, with ZFS built against it. The kernel is built with
    # clang + BTF, which the ZFS build needs help with:
    # - modules' BTF step (gen-btf.sh) needs llvm-objcopy on PATH;
    # - the kernel's make flags carry CC=<unwrapped clang> (no libc headers),
    #   which would also compile ZFS userspace; modules get KERNEL_CC anyway.
    boot.kernelPackages = lib.mkForce
      ((withZfs (pkgs.linuxPackagesFor auroraKernel)).extend (final: prev: {
        zfs_cachyos = prev.zfs_cachyos.overrideAttrs (old: {
          nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.llvmPackages_22.llvm ];
          makeFlags = builtins.filter (flag: !(lib.hasPrefix "CC=" flag)) old.makeFlags;
        });
      }));
    # nixpkgs' aggregateModules merges a .ko.cer for every module outside
    # modules.order; Aurora's kernel ships extra/apfs.ko without one (its
    # modules.cer is empty and signatures aren't enforced), so supply an empty one.
    boot.extraModulePackages = [
      (pkgs.runCommand "aurora-apfs-cer" { } ''
        install -Dm444 /dev/null \
          $out/lib/modules/${config.boot.kernelPackages.kernel.modDirVersion}/extra/apfs.ko.cer
      '')
    ];
    # Aurora's Steam instead of steam-asahi: Valve's native ARM64 client in a
    # 4K page process tree (userpages, no muvm), with Aurora's ARM64 Proton
    # (select Aurora-Proton11-9 per game) and GameMode integration; see
    # nixos-aurora's docs/gaming.md. Reuses ~/.local/share/Steam via ~/.steam/root.
    programs.steam-asahi.enable = lib.mkForce false;
    programs.steam = {
      enable = true;
      package = aurora.packages.aarch64-linux.steam;
    };
    # As nixos-aurora's modules/steam.nix (not part of its hardware module):
    # no x86-only 32-bit driver environment on ARM64.
    hardware.graphics.enable32Bit = lib.mkForce false;
    services.pipewire.alsa.support32Bit = lib.mkForce false;
    services.pulseaudio.support32Bit = lib.mkForce false;
    # Aurora's steam registers game processes with gamemoded when it's available
    programs.gamemode.enable = true;

    # x86 apps (appleSilicon.x86Packages) without muvm too: on the host in a
    # 4K page process tree, through Aurora's FEX (or box64), with Aurora's x86
    # Mesa (same commit as the host driver; nixpkgs' Mesa falls back to
    # llvmpipe on this kernel), patched to load nixpkgs' x86 libraries.
    lumpiasty.appleSilicon = {
      x86Runner = "userpages";
      userpagesPackage = aurora.packages.aarch64-linux.userpages;
      fexPackage = aurora.packages.aarch64-linux.fex;
      x86Mesa = p: p.callPackage ../../pkgs/aurora-mesa-x86 {
        # build natively, see the package
        inherit (pkgs) runCommand patchelf binutils-unwrapped;
        guestMesa = aurora.packages.x86_64-linux.fex-mesa;
      };
    };
  };

  # Swap
  swapDevices = [
    { device = "/dev/zvol/m1-ssd/swap"; randomEncryption.enable = true; }
  ];

  # Storage
  fileSystems."/" =
    {
      device = "m1-ssd/root";
      fsType = "zfs";
    };
  fileSystems."/nix" =
    {
      device = "m1-ssd/nix";
      fsType = "zfs";
    };
  fileSystems."/var" =
    {
      device = "m1-ssd/var";
      fsType = "zfs";
    };
  fileSystems."/home" =
    {
      device = "m1-ssd/home";
      fsType = "zfs";
    };

  fileSystems."/boot" =
    { device = "/dev/disk/by-uuid/23CF-0A05";
      fsType = "vfat";
      options = [ "fmask=0077" "dmask=0077" ];
    };

  # Config modules
  lumpiasty = {
    pc = true;
    enablePlasma = true;
    intelCpu = false;
    amdCpu = false;
    noMitigations = false;
    enablePulseaudio = true;
    sshd = true;
    users.user = true;
    laptop = true;
    gaming = false; # steam is x86_64-only, see appleSilicon.x86Emulation
    appleSilicon.x86Emulation = true;
    # x86-only apps, run in muvm (FEX by default).
    # Chromium/CEF apps don't work under FEX yet: their helper processes crash
    # (FEX-Emu/FEX#5847, #5453, #2336); box64 handles teamspeak6-client.
    # teamspeak3 (pkgs/teamspeak3, QtWebEngine ~Chromium 87) works under FEX.
    appleSilicon.x86Packages = p: [
      p.winbox4
      p.teamspeak3
      {
        package = p.teamspeak6-client;
        emu = "box";
        # Go's signal-based preemption crashes its Go parts under emulation
        env = [ "GODEBUG=asyncpreemptoff=1" ];
      }
    ];
    enableTailscale = true;
    ipv6Mostly = true;
    scx = false;
  };

  # Let nix build x86_64-linux derivations under qemu-user (binfmt), so unfree
  # x86 apps (appleSilicon.x86Packages) can be built without an x86 machine.
  # Free x86 dependencies are still substituted from cache.nixos.org.
  # qemu runs 4K page guests on the 16K kernel; works for simple build steps,
  # untested for anything heavy.
  boot.binfmt.emulatedSystems = [ "x86_64-linux" ];

  # Native ARM64 Steam client running in a 4K page muvm microVM
  # (https://github.com/thatwhichisdev/steam-asahi). Steam itself is
  # downloaded from Valve at runtime; x86 games need ARM64 Proton.
  # Experimental, enable after the base system is installed.
  programs.steam-asahi = {
    enable = true;
    users = [ "user" ];
  };
  # Steam's runtime still needs gtk2, which nixpkgs marks broken ahead of removal
  nixpkgs.config.problems.handlers = lib.mkIf config.programs.steam-asahi.enable {
    "gtk+".broken = "warn";
  };

  networking.networkmanager.wifi.backend = "iwd";

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. Set at first install; don't change afterwards.
  system.stateVersion = "26.11";
}
