{ config, lib, options, pkgs, aurora, ... }:

# Aurora's modules over nixos-apple-silicon, and the boot chain they install.
let
  # Aurora's package set, built as its flake builds it, so these are the
  # derivations in its binary cache. Shared with the other files here.
  auroraPkgs = import aurora.inputs.nixpkgs {
    system = "aarch64-linux";
    overlays = [ aurora.inputs.apple-silicon.overlays.default aurora.overlays.default ];
    config.problems.handlers."gtk+".broken = "warn";
  };

  # Whether aurora-stub qualifies this Mac for a boot stub upgrade (new stub
  # firmware + Aura Stage 1). Its table ships only in the tool's source; it's
  # read at build time, so an Aurora update that qualifies the board shows up
  # at the next rebuild.
  board = "j314s";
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
  qualifiedRows = lib.filter (r: (r.board or "") == board && (r.qualified or false))
    (if stubRows == null then [ ] else stubRows);
  stubQualified = qualifiedRows != [ ];
in
{
  _module.args.auroraPkgs = auroraPkgs;

  imports = [
    aurora.nixosModules.hardware
    # Writes Aurora's Stage 2 to the ESP on every bootloader install, checked
    # (nixos-aurora docs/updates.md). The Asahi installer's Stage 1 is too old
    # for aura's trial-then-commit, so the new m1n1/boot.bin replaces the old
    # one directly (kept as boot.bin.old).
    aurora.nixosModules.installed
  ];

  hardware.asahi.enable = true;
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
  aurora.stage2.requiredBoards = options.aurora.stage2.requiredBoards.default ++ [ "j314s" ];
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
       + "update the stub-upgrade check in hosts/nixos/m1/aurora.nix.")
    ++ lib.optional stubQualified
      ("aurora-stub now qualifies ${board} for stub firmware "
       + lib.concatMapStringsSep ", " (r: "${r.firmware} (${r.build})") qualifiedRows
       + ": the boot stub upgrade is available and the login reminder is back. "
       + "Preview it with `sudo aurora-stub upgrade-stub --version beta --dry-run`, "
       + "then drop this check from hosts/nixos/m1/aurora.nix.");
}
