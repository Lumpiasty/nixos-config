{ config, lib, options, aurora, auroraPkgs, ... }:

# Speaker protection with speakersafetyd + Asahi's speaker DSP graph, not
# Aurora's default speakerguardd v2: it doesn't qualify the J314 yet (no
# "protected playback row" for AID8, no tuning bundle), which leaves the
# speakers at the kernel's safe floor.
#
# Aurora's hardware module has no switch for this, so this does what
# `aurora.speakers.stack = "speakersafetyd"` does in nixos-aurora's
# modules/audio.nix. When that option reaches the hardware module, use it.
{
  warnings = lib.optional (lib.hasAttrByPath [ "aurora" "speakers" "stack" ] options)
    ("aurora.speakers.stack is now available in Aurora's hardware module: replace the "
     + "hand-wired block in hosts/nixos/m1/speakers.nix with "
     + "`aurora.speakers.stack = \"speakersafetyd\";`");

  # v2 and the speaker upgrade tool, masked
  systemd.services = lib.genAttrs [
    "speakerguardd-v2" "speakerguardd-v2-provision" "speakerguardd-v2-selfcheck"
    "speakerguardd-v2-switchtest" "speakerguardd-v2-seat" "speakerguardd-v2-sleep"
    "aurora-speaker-upgrade"
  ] (_: { enable = false; }) // {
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
}
