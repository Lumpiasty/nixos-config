{ ... }:

# 16 GB of unified memory, shared with the GPU (whose memory is pinned and
# can't be swapped). Found while chasing Cyberpunk 2077's D3D12MA "Out of
# memory" crashes; see mesa.nix for the driver side.
{
  systemd.tmpfiles.rules = [
    # Aurora's platform module sets this to `always` (99-aurora-mthp-2m.conf).
    # 2 MiB anonymous mTHP made CPU-side memory nearly unswappable (swpout 0,
    # hundreds of swpout fallbacks, compaction failing); with it off, the same
    # load swapped ~2 GiB out and completed. systemd-tmpfiles keeps the first
    # rule for a path and NixOS's 00-nixos.conf sorts before Aurora's file, so
    # this wins (the journal logs Aurora's rule as a duplicate).
    "w /sys/kernel/mm/transparent_hugepage/hugepages-2048kB/enabled - - - - never"

    # zswap: a compressed cache in front of swap. It absorbed multi-GB bursts
    # in RAM (~3.5:1 with zstd) where the disk swap couldn't keep up. The
    # shrinker moves cold pages on to the swap partition, so the pool doesn't
    # keep holding RAM. Set here, not on the kernel command line: zstd is a
    # module, and zswap falls back to lzo if it isn't there at boot.
    "w /sys/module/zswap/parameters/compressor - - - - zstd"
    "w /sys/module/zswap/parameters/max_pool_percent - - - - 25"
    "w /sys/module/zswap/parameters/shrinker_enabled - - - - Y"
    "w /sys/module/zswap/parameters/enabled - - - - Y"
  ];

  boot.kernel.sysctl = {
    "vm.swappiness" = 180; # swap (cheap now) rather than drop file cache
    "vm.watermark_boost_factor" = 0;
    "vm.watermark_scale_factor" = 125; # start background reclaim earlier
    "vm.page-cluster" = 0; # no swap readahead: zswap is random-access
  };
}
