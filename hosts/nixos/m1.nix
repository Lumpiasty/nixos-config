{ config, lib, pkgs, nix-cachyos-kernel, aurora, ... }:

# Apple M1 Pro MacBook Pro (J314s) running Aurora Silicon's Apple Silicon stack
# (github:aurora-silicon/nixos-aurora) on top of nixos-apple-silicon.
# Boot chain: Asahi installer's Stage 1 m1n1 -> Aurora's Stage 2 (aura, the
# kernel's device trees, U-Boot) -> systemd-boot.
# Root on natively encrypted ZFS, like acer.
let
  # Aurora's own package set, built exactly as its flake builds it, so these
  # are the derivations in Aurora's binary cache.
  auroraPkgs = import aurora.inputs.nixpkgs {
    system = "aarch64-linux";
    overlays = [ aurora.inputs.apple-silicon.overlays.default aurora.overlays.default ];
    config.problems.handlers."gtk+".broken = "warn";
  };
  # As Aurora's flake builds its speaker packages (they embed amixer)
  auroraSpeakerPkgs = auroraPkgs.extend (final: _: { alsa-utils = final.aurora-alsa-utils; });

  # Upstream ZFS often lags behind the kernel version, so build CachyOS's ZFS
  # fork (which tracks the newest kernels) against the kernel.
  # The nix-cachyos-kernel flake only exposes x86_64-linux outputs, so we call
  # its zfs-cachyos expression directly instead of using cachyosKernels.
  withZfs = kernelPackages: kernelPackages.extend (final: prev: {
    zfs_cachyos = final.callPackage "${nix-cachyos-kernel}/zfs-cachyos" {
      # the package only uses inputs.nixpkgs to locate zfs/generic.nix
      inputs.nixpkgs.outPath = pkgs.path;
      variant = "linux-cachyos";
    };
  });

  kernel = config.aurora.hardware.packages.kernel;
  # Aurora boots through GRUB and its kernel's `features` lack efiBootStub,
  # which systemd-boot asserts on; the kernel itself is built with the stub.
  auroraKernel =
    assert lib.assertMsg ((kernel.config.CONFIG_EFI_STUB or "n") == "y")
      "Aurora kernel lacks CONFIG_EFI_STUB, systemd-boot can't start it";
    kernel // { features = (kernel.features or { }) // { efiBootStub = true; }; };
in
{
  imports = [
    aurora.nixosModules.hardware
    # Writes Aurora's Stage 2 to the ESP on every bootloader install
    # (nixos-rebuild switch/boot), checked; see nixos-aurora's docs/updates.md.
    # Stage 1 (the Asahi installer's m1n1) is never touched. Asahi's Stage 1 is
    # too old for aura's trial-then-commit: the new m1n1/boot.bin replaces the
    # old one directly, which is kept as m1n1/boot.bin.old.
    aurora.nixosModules.installed
  ];

  # Identity
  networking.hostName = "m1";
  # Generate a new one before install: head -c4 /dev/urandom | od -A none -t x4
  networking.hostId = "eee4fa71";

  nixpkgs.hostPlatform = "aarch64-linux";

  # Hardware: nixos-apple-silicon underneath, Aurora's kernel (+ userpages,
  # user4k=on), Mesa, audio (speakerguardd v2), firmware handoff, platform
  # tools and binary cache over it.
  hardware.asahi.enable = true;
  aurora.hardware = {
    kernel.enable = true;
    graphics.enable = true;
    audio.enable = true;
    firmware.enable = true;
    platform.enable = true;
    substituter.enable = true;
  };
  # Aurora's firmware handoff and audio replace nixos-apple-silicon's, as in
  # nixos-aurora's own default module.
  hardware.asahi.extractPeripheralFirmware = false;
  hardware.asahi.setupAsahiSound = false;
  hardware.bluetooth.enable = true;

  # Speakers: speakersafetyd + Asahi's speaker DSP graph instead of Aurora's
  # default speakerguardd v2, which doesn't qualify the J314 yet (no
  # "protected playback row" for AID8, no tuning bundle), leaving the speakers
  # at the kernel's safe floor. The hardware module has no switch for this, so
  # as aurora.speakers.stack = "speakersafetyd" does in nixos-aurora's
  # modules/audio.nix:
  # - v2 and its upgrade units masked;
  # - speakersafetyd, its kernel interlock armed by aurora-speaker-stack
  #   (which refuses unless speaker-stack.conf selects it and WirePlumber's
  #   speaker DSP chain is complete);
  # - Asahi's speaker graphs, FIRs and raw speaker volume lock in WirePlumber.
  systemd.services = lib.genAttrs [
    "speakerguardd-v2" "speakerguardd-v2-provision" "speakerguardd-v2-selfcheck"
    "speakerguardd-v2-switchtest" "speakerguardd-v2-seat" "speakerguardd-v2-sleep"
    "aurora-speaker-upgrade"
  ] (_: { enable = false; }) // {
    speakersafetyd = {
      enable = true;
      overrideStrategy = "asDropin";
      serviceConfig.ExecStartPre = [
        "+${auroraSpeakerPkgs.aurora-speaker-stack}/bin/aurora-speaker-stack interlock-apply"
      ];
    };
  };
  systemd.paths.speakerguardd-v2-seat.enable = false;
  systemd.user.services.speakerguardd-v2-graph.enable = false;
  systemd.user.services.speakerguardd-v2-session.enable = false;
  systemd.packages = [ auroraPkgs.speakersafetyd-nixpkgs ];
  services.udev.packages = [ auroraPkgs.speakersafetyd-nixpkgs ];
  services.pipewire.wireplumber.configPackages = [ auroraPkgs.aurora-audio-legacy-speakers ];
  services.pipewire.wireplumber.extraLv2Packages = [ auroraPkgs.bankstown-lv2 auroraPkgs.lsp-plugins ];
  environment.etc."aurora/speaker-stack.conf".text = "stack=speakersafetyd\n";
  # interlock-apply checks the WirePlumber configuration the user service reads
  environment.etc."aurora/wireplumber-data-dirs".text =
    "${config.systemd.user.services.wireplumber.environment.XDG_DATA_DIRS or ""}\n";

  # installed.nix takes aura and its Stage 2 updater from pkgs (Aurora's
  # overlay provides them in its own setup); take just those from Aurora:
  # aura, its Stage 2 updater, and the U-Boot built into Stage 2 (otherwise
  # nixos-apple-silicon's own recipe from our nixpkgs, which Aurora doesn't test).
  nixpkgs.overlays = [
    (final: prev: { inherit (auroraPkgs) m1n1 aurora-stage2 uboot-asahi; })
  ];
  # Fail the build if this Mac's device tree is missing from Stage 2
  aurora.stage2.requiredBoards = [ "j700" "j616s" "j614s" "j314s" ];
  # Keep the notch rows out of the framebuffer (black bar, as on Asahi): aura
  # shows them by default on notched panels, and the kernel follows aura's
  # choice (chosen.aurora,show-notch). Appended to Stage 2 as aura config.
  boot.m1n1ExtraOptions = "chosen.aurora,show-notch=0";

  # Bootloader.
  boot.loader.systemd-boot.enable = true;
  # U-Boot's UEFI can't persist EFI variables
  boot.loader.efi.canTouchEfiVariables = false;
  # Asahi installer's ESP is ~500MB, keep it from filling with kernels+initrds
  boot.loader.systemd-boot.configurationLimit = 5;
  boot.initrd.compressor = "zstd";
  boot.initrd.compressorArgs = [ "-19" "-T0" ];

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
  boot.supportedFilesystems.zfs = true;
  boot.zfs.package = config.boot.kernelPackages.zfs_cachyos;
  # Prompt for the pool passphrase in initrd
  boot.zfs.requestEncryptionCredentials = true;

  # Aurora's Steam: Valve's native ARM64 client in a 4K page process tree
  # (userpages), with Aurora's ARM64 Proton (select Aurora-Proton11-9 per game)
  # and GameMode integration; see nixos-aurora's docs/gaming.md.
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
    gaming = false; # nixpkgs' steam is x86_64-only; Aurora's is set above
    appleSilicon.x86Emulation = true;
    # x86 apps run on the host in a 4K page process tree (userpages), through
    # Aurora's FEX (or box64), with Aurora's x86 Mesa (same commit as the host
    # driver; nixpkgs' Mesa falls back to llvmpipe on this kernel), patched to
    # load nixpkgs' x86 libraries.
    appleSilicon.userpagesPackage = aurora.packages.aarch64-linux.userpages;
    appleSilicon.fexPackage = aurora.packages.aarch64-linux.fex;
    appleSilicon.x86Mesa = p: p.callPackage ../../pkgs/aurora-mesa-x86 {
      # build natively, see the package
      inherit (pkgs) runCommand patchelf binutils-unwrapped;
      guestMesa = aurora.packages.x86_64-linux.fex-mesa;
    };
    # x86-only apps (FEX by default).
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
      {
        package = p.spotify;
        emu = "box";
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

  networking.networkmanager.wifi.backend = "iwd";

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. Set at first install; don't change afterwards.
  system.stateVersion = "26.11";
}
