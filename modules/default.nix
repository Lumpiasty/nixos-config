{ ... }:

{
  imports = [
    ./options.nix

    hardware/intel-cpu.nix
    hardware/amd-cpu.nix
    hardware/no-mitigations.nix
    hardware/acer-undervolt.nix
    hardware/apple-silicon.nix

    system/nixpkgs.nix
    system/location.nix
    system/shell.nix
    system/users.nix
    system/ssh.nix
    system/gaming.nix
    system/game-streaming.nix
    system/reboot-to-windows.nix
    system/ipv6-mostly.nix
    system/nix.nix
    system/zfs.nix
    system/hosts.nix

    desktop/plasma.nix
    desktop/pulseaudio.nix
    desktop/audio-rt.nix
    desktop/tailscale.nix
    desktop/headsetcontrol.nix
  ];
}