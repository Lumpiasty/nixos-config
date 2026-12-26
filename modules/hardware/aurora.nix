{ config, lib, options, pkgs, aurora, nix-cachyos-kernel, ... }:

# Aurora Silicon's Apple Silicon stack (github:aurora-silicon/nixos-aurora),
# which builds on nixos-apple-silicon. The host imports aurora's hardware and
# installed modules; this module configures them, the kernel/Mesa/speaker
# workarounds and Aurora's native ARM64 Steam.
let
  cfg = config.lumpiasty.appleSilicon;

  # Aurora's package set, built as its flake builds it, so these are the
  # derivations in its binary cache.
  auroraPkgs = import aurora.inputs.nixpkgs {
    system = "aarch64-linux";
    overlays = [ aurora.inputs.apple-silicon.overlays.default aurora.overlays.default ];
    config.problems.handlers."gtk+".broken = "warn";
  };

  # Whether aurora-stub qualifies this Mac for a boot stub upgrade (new stub
  # firmware + Aura Stage 1). Its table ships only in the tool's source; it's
  # read at build time, so an Aurora update that qualifies the board shows up
  # at the next rebuild.
  stubTable = pkgs.runCommand "aurora-stub-qualified-firmware.json" { } ''
    src=${auroraPkgs.aurora-stub-tools.src}
    f=crates/aurora-stub/data/qualified-firmware.json
    if [ -d "$src" ]; then
      cp "$src/$f" "$out" 2>/dev/null || echo '{}' > "$out"
    else
      tar -xzf "$src" --wildcards --strip-components=1 "*/$f" 2>/dev/null \
        && cp "$f" "$out" || echo '{}' > "$out"
    fi
  '';
  stubRows = (builtins.fromJSON (builtins.readFile stubTable)).rows or null;
  qualifiedRows = lib.filter (r: (r.board or "") == cfg.board && (r.qualified or false))
    (if stubRows == null then [ ] else stubRows);
  stubQualified = qualifiedRows != [ ];

  # Aurora's kernel (user4k=on, userpages) with ZFS built against it.
  kernel = config.aurora.hardware.packages.kernel;
  # The kernel is built with the EFI stub but doesn't declare
  # features.efiBootStub, which systemd-boot asserts on.
  auroraKernel =
    assert lib.assertMsg ((kernel.config.CONFIG_EFI_STUB or "n") == "y")
      "Aurora kernel lacks CONFIG_EFI_STUB, systemd-boot can't start it";
    kernel // { features = (kernel.features or { }) // { efiBootStub = true; }; };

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
  #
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
  config = lib.mkIf cfg.enable {
    /* Aurora's modules over nixos-apple-silicon, and the boot chain they
       install. The host imports aurora.nixosModules.hardware and
       aurora.nixosModules.installed. */
    hardware.asahi.enable = true;
    # Aurora supplies the AVD firmware (the pinned 2026-11-21 avd-fw with
    # per-codec VP pools and multi-VP decoding) and the VA-API driver below.
    # nixos-apple-silicon's video module defaults avd.enable to true and adds
    # its older pkgs.avd-fw, whose files shadow Aurora's in the combined
    # firmware tree. Disable it; Aurora's hardware.firmware entry and
    # libva-v4l2-request-avd cover the decoder.
    hardware.asahi.avd.enable = false;
    # Aurora's firmware handoff and audio replace nixos-apple-silicon's, as in
    # nixos-aurora's own default module.
    hardware.asahi.extractPeripheralFirmware = false;
    hardware.asahi.setupAsahiSound = false;
    # All default to true; listed to show what Aurora provides.
    aurora.hardware = {
      kernel.enable = true;
      graphics.enable = true;
      audio.enable = true;
      firmware.enable = true;
      platform.enable = true;
      substituter.enable = true;
    };

    # installed.nix builds Stage 2 from pkgs.m1n1, pkgs.uboot-asahi and
    # pkgs.aurora-stage2, which Aurora's own setup gets from its overlay. Take
    # Aurora's builds (in its cache), not nixos-apple-silicon's recipes.
    nixpkgs.overlays = [
      (final: prev: {
        m1n1 = config.aurora.hardware.packages.aura;
        uboot-asahi = config.aurora.hardware.packages.uboot;
        inherit (auroraPkgs) aurora-stage2;
      })
    ];
    # Fail the build if this Mac's device tree is missing from Stage 2
    aurora.stage2.requiredBoards = options.aurora.stage2.requiredBoards.default ++ [ cfg.board ];
    # Black bar over the notch, as on Asahi: aura shows it by default, and the
    # kernel follows aura's choice (chosen.aurora,show-notch). Appended to
    # Stage 2 as aura config.
    boot.m1n1ExtraOptions = "chosen.aurora,show-notch=0";

    boot.loader.systemd-boot.enable = true;
    # The ESP is ~500 MB: keep it from filling with kernels and initrds
    boot.loader.systemd-boot.configurationLimit = 5;
    # Smaller initrds, for the same reason (Aurora's default is -1)
    boot.initrd.compressorArgs = [ "-19" "-T0" ];

    # Aurora's login reminder offers the stub upgrade to every board, but
    # aurora-stub refuses unqualified ones. Defer it (the reminder treats the
    # file's "forever" as deferred) until the table qualifies this board; then
    # remove the deferral, so the reminder comes back, and warn at rebuild.
    systemd.tmpfiles.rules =
      if stubQualified then [
        "r /var/lib/aurora-stub/offer-deferred"
      ] else [
        "d /var/lib/aurora-stub 0755 root root -"
        "f /var/lib/aurora-stub/offer-deferred 0644 root root - forever"
      ];
    warnings =
      lib.optional (stubRows == null)
        ("aurora-stub's qualification table wasn't found in its source; "
         + "update the stub-upgrade check in modules/hardware/aurora.nix.")
      ++ lib.optional stubQualified
        ("aurora-stub now qualifies ${cfg.board} for stub firmware "
         + lib.concatMapStringsSep ", " (r: "${r.firmware} (${r.build})") qualifiedRows
         + ": the boot stub upgrade is available and the login reminder is back. "
         + "Preview it with `sudo aurora-stub upgrade-stub --version beta --dry-run`, "
         + "then drop this check from modules/hardware/aurora.nix.")
      ++ lib.optional (lib.hasAttrByPath [ "aurora" "speakers" "stack" ] options)
        ("aurora.speakers.stack is now available in Aurora's hardware module: replace the "
         + "hand-wired block in modules/hardware/aurora.nix with "
         + "`aurora.speakers.stack = \"speakersafetyd\";`");

    # --- Kernel ------------------------------------------------------------
    # linuxPackagesFor ignores boot.kernelPatches
    assertions = [{
      assertion = config.boot.kernelPatches == [ ];
      message = "m1 uses Aurora's kernel as is: boot.kernelPatches would be ignored.";
    }];

    # mkForce: nixos-apple-silicon sets the Asahi kernel at normal priority.
    # Upstream ZFS often lags the kernel, so build CachyOS's ZFS fork against
    # it. That flake only exposes x86_64-linux outputs, so call its zfs-cachyos
    # expression directly. The kernel is built with clang + BTF, which ZFS needs
    # help with:
    # - modules' BTF step (gen-btf.sh) needs llvm-objcopy on PATH;
    # - the kernel's make flags carry CC=<unwrapped clang> (no libc headers),
    #   which would also compile ZFS userspace; modules get KERNEL_CC anyway.
    boot.kernelPackages = lib.mkForce
      ((pkgs.linuxPackagesFor auroraKernel).extend (final: prev: {
        zfs_cachyos = (final.callPackage "${nix-cachyos-kernel}/zfs-cachyos" {
          # the package only uses inputs.nixpkgs to locate zfs/generic.nix
          inputs.nixpkgs.outPath = pkgs.path;
          variant = "linux-cachyos";
        }).overrideAttrs (old: {
          nativeBuildInputs = old.nativeBuildInputs
            ++ [ pkgs."llvmPackages_${lib.versions.major kernel.stdenv.cc.version}".llvm ];
          makeFlags = builtins.filter (flag: !(lib.hasPrefix "CC=" flag)) old.makeFlags;
          # kmodigest's signature is appended after the ELF; strip rewrites
          # modules and drops it, which the kernel image's verify-modules rejects.
          stripExclude = (old.stripExclude or [ ]) ++ [ "*.ko" ];
        });
      }));
    boot.supportedFilesystems.zfs = true;
    boot.zfs.package = config.boot.kernelPackages.zfs_cachyos;

    # nixpkgs' aggregateModules merges a .ko.cer for every module outside
    # modules.order; the kernel ships extra/apfs.ko without one (its
    # modules.cer is empty and signatures aren't enforced), so supply an empty one.
    boot.extraModulePackages = [
      (pkgs.runCommand "aurora-apfs-cer" { } ''
        install -Dm444 /dev/null \
          $out/lib/modules/${config.boot.kernelPackages.kernel.modDirVersion}/extra/apfs.ko.cer
      '')
    ];

    # --- Firmware / AVD decode --------------------------------------------
    # Aurora points firmware_class.path at /run/aurora-firmware/vendorfw, and
    # the kernel falls back to /lib/firmware. That was a real directory on this
    # install (only an empty vendor/), not the symlink to
    # /run/current-system/firmware that Aurora's restore-search-path.sh only
    # creates when the path is absent. The fallback therefore saw neither
    # apple/avd-fw-v3-t0.bin (apple_avd failed to probe, so no /dev/video AVD
    # node for VA-API) nor regulatory.db. Replace it during activation, before
    # stage-2 udev coldplug probes devices.
    system.activationScripts.auroraFirmwareFallback = {
      deps = [ "auroraFirmwarePath" ];
      text = ''
        if [ -d /lib/firmware ] && [ ! -L /lib/firmware ]; then
          rm -rf /lib/firmware
        fi
        ln -sfn /run/current-system/firmware /lib/firmware
      '';
    };
    # --- Mesa --------------------------------------------------------------
    # Aurora's hardware module sets this with mkOverride 900; a plain
    # definition wins.
    hardware.graphics.package = mesa;

    # --- Speakers ----------------------------------------------------------
    # Speaker protection with speakersafetyd + Asahi's speaker DSP graph, not
    # Aurora's default speakerguardd v2: it doesn't qualify the J314 yet (no
    # "protected playback row" for AID8, no tuning bundle), which leaves the
    # speakers at the kernel's safe floor.
    #
    # Aurora's hardware module has no switch for this, so this does what
    # `aurora.speakers.stack = "speakersafetyd"` does in nixos-aurora's
    # modules/audio.nix. When that option reaches the hardware module, use it.

    # v2 and the speaker upgrade tool, masked
    systemd.services = lib.genAttrs [
      "speakerguardd-v2" "speakerguardd-v2-provision" "speakerguardd-v2-selfcheck"
      "speakerguardd-v2-switchtest" "speakerguardd-v2-seat" "speakerguardd-v2-sleep"
      "aurora-speaker-upgrade"
    ] (_: { enable = false; }) // {
      # On a live switch, activation runs before /run/current-system moves to
      # the new generation, and apple_avd has already failed its boot probe.
      # Retry after the switch (or on any boot where udev raced the path).
      aurora-avd-reprobe = {
        description = "Retry Apple Video Decoder probe after firmware path repair";
        wantedBy = [ "multi-user.target" ];
        after = [ "local-fs.target" "systemd-udevd.service" "aurora-vendor-firmware.service" ];
        serviceConfig.Type = "oneshot";
        script = ''
          for dev in /sys/bus/platform/devices/*.avd; do
            [ -e "$dev" ] || continue
            name="''${dev##*/}"
            if [ ! -e "/sys/bus/platform/drivers/avd/$name" ]; then
              ${pkgs.kmod}/bin/modprobe -r apple_avd 2>/dev/null || true
              ${pkgs.kmod}/bin/modprobe apple_avd 2>/dev/null || true
            fi
          done
        '';
      };
      # The kernel interlock is armed by aurora-speaker-stack, which refuses
      # unless speaker-stack.conf selects speakersafetyd and WirePlumber's
      # speaker DSP chain is complete.
      speakersafetyd = {
        enable = true;
        overrideStrategy = "asDropin";
        serviceConfig.ExecStartPre = [
          "+${aurora.packages.aarch64-linux.speaker-stack}/bin/aurora-speaker-stack interlock-apply"
        ];
      };
    };
    systemd.paths.speakerguardd-v2-seat.enable = false;
    systemd.user.services.speakerguardd-v2-graph.enable = false;
    systemd.user.services.speakerguardd-v2-session.enable = false;
    systemd.packages = [ auroraPkgs.speakersafetyd-nixpkgs ];
    services.udev.packages = [ auroraPkgs.speakersafetyd-nixpkgs ];

    # Asahi's speaker graphs, FIRs and raw speaker volume lock
    services.pipewire.wireplumber.configPackages = [ auroraPkgs.aurora-audio-legacy-speakers ];
    services.pipewire.wireplumber.extraLv2Packages = [ auroraPkgs.bankstown-lv2 auroraPkgs.lsp-plugins ];

    environment.etc."aurora/speaker-stack.conf".text = "stack=speakersafetyd\n";
    # interlock-apply checks the WirePlumber configuration the user service reads
    environment.etc."aurora/wireplumber-data-dirs".text =
      "${config.systemd.user.services.wireplumber.environment.XDG_DATA_DIRS or ""}\n";

    # --- x86 emulation packages -------------------------------------------
    # Aurora ships userpages, FEX and the x86 Mesa for its kernel; hosts only
    # pick which apps to wrap in lumpiasty.appleSilicon.x86Packages.
    lumpiasty.appleSilicon = {
      # Aurora's Steam: Valve's native ARM64 client in a 4K page process tree
      # (userpages), with Aurora's ARM64 Proton (select Aurora-Proton11-9 per
      # game) and GameMode integration; see nixos-aurora's docs/gaming.md.
      # home-modules/gaming.nix installs it for the user on ARM64.
      steamPackage = lib.mkDefault aurora.packages.aarch64-linux.steam;
      userpagesPackage = lib.mkDefault aurora.packages.aarch64-linux.userpages;
      fexPackage = lib.mkDefault aurora.packages.aarch64-linux.fex;
      # Aurora's x86 Mesa (same commit as the host driver; nixpkgs' Mesa falls
      # back to llvmpipe on this kernel), patched to load nixpkgs' x86 libraries.
      x86Mesa = lib.mkDefault (p: p.callPackage ../../pkgs/aurora-mesa-x86 {
        # build natively, see the package
        inherit (pkgs) runCommand patchelf binutils-unwrapped;
        guestMesa = aurora.packages.x86_64-linux.fex-mesa;
      });
    };
  };
}
