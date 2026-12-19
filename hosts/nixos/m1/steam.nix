{ lib, aurora, ... }:

# Aurora's Steam: Valve's native ARM64 client in a 4K page process tree
# (userpages), with Aurora's ARM64 Proton (select Aurora-Proton11-9 per game)
# and GameMode integration; see nixos-aurora's docs/gaming.md.
{
  programs.steam = {
    enable = true;
    package = aurora.packages.aarch64-linux.steam;
  };
  # Aurora's steam registers game processes with gamemoded when it's there
  programs.gamemode.enable = true;

  # As nixos-aurora's modules/steam.nix (not part of its hardware module): no
  # x86-only 32-bit driver environment on ARM64. mkForce, since nixpkgs' steam
  # module and modules/desktop/pulseaudio.nix turn these on.
  hardware.graphics.enable32Bit = lib.mkForce false;
  services.pipewire.alsa.support32Bit = lib.mkForce false;
}
