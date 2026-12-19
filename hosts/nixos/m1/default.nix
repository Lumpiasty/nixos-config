{ ... }:

# Apple M1 Pro MacBook Pro (J314s) on Aurora Silicon's Apple Silicon stack
# (github:aurora-silicon/nixos-aurora), which builds on nixos-apple-silicon.
# Boot chain: Stage 1 m1n1 (from the Asahi installer, never touched) ->
# Aurora's Stage 2 (aura, device trees, U-Boot) -> systemd-boot.
# Root on natively encrypted ZFS, like acer.
#
#   aurora.nix    Aurora's modules, hardware switches, Stage 2 and bootloader
#   kernel.nix    Aurora's kernel with ZFS
#   memory.nix    swap and huge-page settings for 16 GB shared with the GPU
#   mesa.nix      Aurora's Mesa with a smaller free-memory reserve
#   speakers.nix  speakersafetyd (Aurora's default doesn't qualify this Mac)
#   steam.nix     Aurora's native ARM64 Steam
#   x86.nix       x86 apps through FEX/box64 in 4K page process trees
#   storage.nix   ZFS datasets, swap, ESP
{
  imports = [
    ./aurora.nix
    ./kernel.nix
    ./memory.nix
    ./mesa.nix
    ./speakers.nix
    ./steam.nix
    ./x86.nix
    ./storage.nix
  ];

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
    gaming = false; # nixpkgs' steam is x86_64-only; Aurora's is set in steam.nix
    enableTailscale = true;
    ipv6Mostly = true;
  };

  # Set at first install; don't change afterwards.
  system.stateVersion = "26.11";
}
