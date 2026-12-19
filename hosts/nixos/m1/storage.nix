{ ... }:

{
  swapDevices = [
    { device = "/dev/zvol/m1-ssd/swap"; randomEncryption.enable = true; }
  ];

  fileSystems."/" = { device = "m1-ssd/root"; fsType = "zfs"; };
  fileSystems."/nix" = { device = "m1-ssd/nix"; fsType = "zfs"; };
  fileSystems."/var" = { device = "m1-ssd/var"; fsType = "zfs"; };
  fileSystems."/home" = { device = "m1-ssd/home"; fsType = "zfs"; };

  # The ESP the Asahi installer created
  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/23CF-0A05";
    fsType = "vfat";
    options = [ "fmask=0077" "dmask=0077" ];
  };
}
