{ config, lib, pkgs, nix-cachyos-kernel, ... }:

# Apple M1 MacBook running NixOS via nixos-apple-silicon (Asahi).
# Boot chain: m1n1 -> U-Boot -> systemd-boot (ESP created by the Asahi installer).
# Root on natively encrypted ZFS, like acer.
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

  # Kernel + ZFS
  # Upstream ZFS often lags behind the Asahi kernel version, so build CachyOS's
  # ZFS fork (which tracks the newest kernels) against the Asahi kernel.
  # The nix-cachyos-kernel flake only exposes x86_64-linux outputs, so we call
  # its zfs-cachyos expression directly instead of using cachyosKernels.
  boot.kernelPackages = lib.mkOverride 90 (
    (config.hardware.asahi.pkgs.linux-asahi.override {
      _kernelPatches = config.boot.kernelPatches;
    }).extend (final: prev: {
      zfs_cachyos = final.callPackage "${nix-cachyos-kernel}/zfs-cachyos" {
        # the package only uses inputs.nixpkgs to locate zfs/generic.nix
        inputs.nixpkgs.outPath = pkgs.path;
        variant = "linux-cachyos";
      };
    })
  );
  boot.supportedFilesystems.zfs = true;
  boot.zfs.package = config.boot.kernelPackages.zfs_cachyos;
  # Prompt for the pool passphrase in initrd
  boot.zfs.requestEncryptionCredentials = true;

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
    # box64 directly on the host: spotify hangs without a window in muvm
    # (with FEX and box64 alike), but runs here with software rendering
    appleSilicon.x86HostPackages = p: [
      { package = p.spotify; args = [ "--disable-gpu" ]; }
    ];
    # Full x86_64 VM wrapper (qemu-system TCG, modules/hardware/x86-vm-wrapper.nix)
    # is still available as a slow fallback, e.g.
    # appleSilicon.x86VmPackages = p: [ p.teamspeak6-client ];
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
