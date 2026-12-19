{ ... }:

{
  # Swap on its own partition, carved out of the macOS container. The old
  # zvol swap (sync=always, inside the encrypted pool) wrote ~8 MiB/s, far
  # too slow for memory bursts; the NVMe underneath takes ~0.1 ms per write.
  # Outside the encrypted pool, so encrypted with a fresh random key at every
  # boot. NixOS reformats it each boot: the label must stay unique.
  swapDevices = [
    {
      device = "/dev/disk/by-partlabel/NIXOS-SWAP";
      randomEncryption = {
        enable = true;
        allowDiscards = true; # TRIM through dm-crypt (reveals only which blocks are free)
      };
      discardPolicy = "both";
    }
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
