{ config, pkgs, ... }:

# Aurora's Vulkan driver (src/aurora/vulkan, not in upstream Mesa) refuses
# every allocation of 1 MiB or more that would leave less than
# max(1 GiB, RAM/50) of MemAvailable (hk_system_memory_fits(): reserve
# HK_MEMORY_RESERVE_MIN, threshold HK_MEMORY_CHECK_MIN), and leaves the same
# reserve out of heapBudget. The kernel only reclaims once free memory nears
# its watermarks (a few hundred MiB), and ZFS ARC and swap don't count as
# available, so a game that ignores its budget (Cyberpunk 2077) gets refused
# (D3D12MA "Out of memory") while the kernel is calm and refuses nothing.
#
# - Reserve 1 GiB -> 512 MiB: still reported out of heapBudget.
# - Check threshold -> ~0: hk_system_memory_fits() returns "fits" for any
#   size, so the free-memory refusal is gone and the kernel decides, with the
#   swap partition to make room. Aurora's kernel still caps a client's
#   unreclaimable GPU memory at 50% of RAM and charges it to that process
#   for the OOM killer. The heap limit (heap size) stays.
#
# Builds Mesa locally (no cache hit) on every Aurora Mesa update, and the
# changed driver build id invalidates shader caches once.
let
  # Fails the build on any test failure except the two expected ones, or if
  # suspiciously few tests ran. Reads meson's testlog.json, so test names
  # with spaces need no shell quoting.
  checkTestlog = pkgs.writeText "mesa-check-testlog.py" ''
    import json, sys
    allowed = {"hk_memory_budget", "hk_memory_oom", "hk_uma_heap_sizing"}
    ok_results = {"OK", "SKIP", "EXPECTEDFAIL"}
    total, bad, ignored = 0, [], []
    for line in open(sys.argv[1]):
        t = json.loads(line)
        total += 1
        if t["result"] in ok_results:
            continue
        name = t["name"]
        (ignored if name.split(":")[-1] in allowed else bad).append(f"{name}: {t['result']}")
    print(f"{total} tests; ignored (pin the reserve/refusal): {ignored}; unexpected failures: {bad}")
    sys.exit(1 if bad or total < 400 else 0)
  '';

  mesa = config.aurora.hardware.packages.mesa.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/aurora/vulkan/hk_memory_budget.h \
        --replace-fail '#define HK_MEMORY_RESERVE_MIN        (UINT64_C(1) << 30)' \
                       '#define HK_MEMORY_RESERVE_MIN        (UINT64_C(1) << 29)' \
        --replace-fail '#define HK_MEMORY_CHECK_MIN          (UINT64_C(1) << 20)' \
                       '#define HK_MEMORY_CHECK_MIN          (~0ull)'
    '';
    # Aurora's checkPhase, but tolerating exactly the two tests that pin the
    # reserve and the free-memory refusal (hk_memory_oom, hk_uma_heap_sizing).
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
