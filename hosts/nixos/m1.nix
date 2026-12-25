{ ... }:

# Apple M1 Pro MacBook Pro (J314s) on Aurora Silicon's Apple Silicon stack
# (github:aurora-silicon/nixos-aurora), which builds on nixos-apple-silicon.
# Boot chain: Stage 1 m1n1 (from the Asahi installer, never touched) ->
# Aurora's Stage 2 (aura, device trees, U-Boot) -> systemd-boot.
# Root on natively encrypted ZFS, like acer.
#
# The reusable Aurora stack (modules, kernel with ZFS, Mesa, speakers, Steam
# and x86 emulation) lives in modules/hardware/aurora.nix; its x86 wrappers are
# in modules/hardware/apple-silicon.nix. This file keeps what is specific to
# this machine.
{
  # Identity
  networking.hostName = "m1";
  # Generate a new one before install: head -c4 /dev/urandom | od -A none -t x4
  networking.hostId = "eee4fa71";
  nixpkgs.hostPlatform = "aarch64-linux";

  hardware.bluetooth.enable = true;
  networking.networkmanager.wifi.backend = "iwd";

  lumpiasty = {
    pc = true;
    enablePlasma = true;
    enablePulseaudio = true;
    sshd = true;
    users.user = true;
    laptop = true;
    gaming = true; # nixpkgs' steam is x86_64-only; Aurora's is in modules/hardware/aurora.nix
    enableTailscale = true;
    ipv6Mostly = true;

    # ZFS ARC isn't counted as available, and game asset streaming kept
    # refilling it; cap it at 1 GiB instead of the default 20% (3.1 GiB).
    zfsArcMax = 1024 * 1024 * 1024;

    appleSilicon = {
      enable = true;
      board = "j314s";
      x86Emulation = true;

      # FEX by default. Chromium/CEF apps crash their helper processes under FEX
      # (FEX-Emu/FEX#5847, #5453, #2336), so those use box64.
      # teamspeak3 (pkgs/teamspeak3, QtWebEngine ~Chromium 87) works under FEX.
      x86Packages = p: [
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
    };
  };

  # 16 GB of unified memory, shared with the GPU (whose memory is pinned and
  # can't be swapped). Tuned while chasing Cyberpunk 2077's D3D12MA "Out of
  # memory" crashes: Aurora's Mesa refuses allocations once MemAvailable gets
  # near its reserve (see modules/hardware/aurora.nix), so what matters is
  # keeping memory that doesn't count as available (zswap's pool, ZFS ARC)
  # small, and letting swap take the rest. These settings took a session from
  # ~15 to ~75 minutes.
  systemd.tmpfiles.rules = [
    # Aurora's platform module sets this to `always` (99-aurora-mthp-2m.conf).
    # 2 MiB anonymous mTHP made CPU-side memory nearly unswappable (swpout 0,
    # hundreds of swpout fallbacks, compaction failing); with it off, the same
    # load swapped ~2 GiB out and completed. systemd-tmpfiles keeps the first
    # rule for a path and NixOS's 00-nixos.conf sorts before Aurora's file, so
    # this wins (the journal logs Aurora's rule as a duplicate).
    "w /sys/kernel/mm/transparent_hugepage/hugepages-2048kB/enabled - - - - never"

    # No zswap (off by default in this kernel; explicit so it stays a
    # decision): its pool held ~1 GB of RAM that doesn't count as available,
    # and the swap partition (below) is fast enough without it.
    "w /sys/module/zswap/parameters/enabled - - - - N"
  ];

  boot.kernel.sysctl = {
    "vm.swappiness" = 180; # swap (cheap on the partition) rather than drop file cache
    "vm.watermark_boost_factor" = 0;
    "vm.watermark_scale_factor" = 125; # start background reclaim earlier
    "vm.page-cluster" = 0; # as tested; swap readahead off
  };

  # Swap on its own partition, carved out of the macOS container. The old
  # zvol swap (sync=always, inside the encrypted pool) wrote ~8 MiB/s, far
  # too slow for memory bursts; the NVMe underneath takes ~0.1 ms per write.
  # Outside the encrypted pool, so encrypted with a fresh random key at every
  # boot. NixOS reformats it each boot: the label must stay unique.
  swapDevices = [
    {
      device = "/dev/disk/by-partlabel/NIXOS-SWAP";
      randomEncryption = {
        enable = true;
        allowDiscards = true; # TRIM through dm-crypt (reveals only which blocks are free)
      };
      discardPolicy = "both";
    }
  ];

  # Prompt for the pool passphrase in initrd
  boot.zfs.requestEncryptionCredentials = true;

  fileSystems."/" = { device = "m1-ssd/root"; fsType = "zfs"; };
  fileSystems."/nix" = { device = "m1-ssd/nix"; fsType = "zfs"; };
  fileSystems."/var" = { device = "m1-ssd/var"; fsType = "zfs"; };
  fileSystems."/home" = { device = "m1-ssd/home"; fsType = "zfs"; };

  # The ESP the Asahi installer created
  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/23CF-0A05";
    fsType = "vfat";
    options = [ "fmask=0077" "dmask=0077" ];
  };

  # Set at first install; don't change afterwards.
  system.stateVersion = "26.11";
}
