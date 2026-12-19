{ config, pkgs, ... }:

# Aurora's Vulkan driver (src/aurora/vulkan, not in upstream Mesa) refuses
# every allocation of 1 MiB or more that would leave less than
# max(1 GiB, RAM/50) of MemAvailable (HK_MEMORY_RESERVE_MIN,
# hk_system_memory_fits()), and leaves the same reserve out of heapBudget.
# Under load the kernel keeps MemAvailable at ~1.05-1.2 GB (its reclaim
# watermarks are a few hundred MiB; ZFS ARC and swap don't count), so on
# 16 GB, games that ignore their budget (Cyberpunk 2077) hit the floor and
# crash with D3D12MA "Out of memory" while the kernel refuses nothing.
# 512 MiB keeps a margin for the compositor; RAM/50 (312 MiB) stays below it.
#
# Builds Mesa locally (no cache hit) on every Aurora Mesa update, and the
# changed driver build id invalidates shader caches once.
let
  # Fails the build on any test failure except the two expected ones, or if
  # suspiciously few tests ran. Reads meson's testlog.json, so test names
  # with spaces need no shell quoting.
  checkTestlog = pkgs.writeText "mesa-check-testlog.py" ''
    import json, sys
    allowed = {"hk_memory_oom", "hk_uma_heap_sizing"}
    ok_results = {"OK", "SKIP", "EXPECTEDFAIL"}
    total, bad, ignored = 0, [], []
    for line in open(sys.argv[1]):
        t = json.loads(line)
        total += 1
        if t["result"] in ok_results:
            continue
        name = t["name"]
        (ignored if name.split(":")[-1] in allowed else bad).append(f"{name}: {t['result']}")
    print(f"{total} tests; ignored (pin the 1 GiB reserve): {ignored}; unexpected failures: {bad}")
    sys.exit(1 if bad or total < 400 else 0)
  '';

  mesa = config.aurora.hardware.packages.mesa.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/aurora/vulkan/hk_device_memory.c \
        --replace-fail '#define HK_MEMORY_RESERVE_MIN   (1ull << 30)' \
                       '#define HK_MEMORY_RESERVE_MIN   (1ull << 29)'
    '';
    # Aurora's checkPhase, but tolerating exactly the two tests that pin the
    # 1 GiB reserve (hk_memory_oom, hk_uma_heap_sizing).
    checkPhase = ''
      runHook preCheck
      meson test --print-errorlogs --num-processes "$NIX_BUILD_CORES" || true
      ${pkgs.python3.interpreter} ${checkTestlog} meson-logs/testlog.json
      runHook postCheck
    '';
  });
in
{
  # Aurora's hardware module sets this with mkOverride 900; a plain
  # definition wins.
  hardware.graphics.package = mesa;
}
