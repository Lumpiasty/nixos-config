{ ... }:

# 16 GB of unified memory, shared with the GPU (whose memory is pinned and
# can't be swapped). Tuned while chasing Cyberpunk 2077's D3D12MA "Out of
# memory" crashes: Aurora's Mesa refuses allocations once MemAvailable gets
# near its reserve (see mesa.nix), so what matters is keeping memory that
# doesn't count as available (zswap's pool, ZFS ARC) small, and letting
# swap take the rest. These settings took a session from ~15 to ~75 minutes.
{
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
    # and the swap partition (storage.nix) is fast enough without it.
    "w /sys/module/zswap/parameters/enabled - - - - N"
  ];

  # ZFS ARC isn't counted as available either, and game asset streaming kept
  # refilling it; cap it at 1 GiB instead of the default 20% (3.1 GiB).
  lumpiasty.zfsArcMax = 1024 * 1024 * 1024;

  boot.kernel.sysctl = {
    "vm.swappiness" = 180; # swap (cheap on the partition) rather than drop file cache
    "vm.watermark_boost_factor" = 0;
    "vm.watermark_scale_factor" = 125; # start background reclaim earlier
    "vm.page-cluster" = 0; # as tested; swap readahead off
  };
}
