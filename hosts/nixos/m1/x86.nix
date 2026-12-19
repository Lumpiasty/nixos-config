{ pkgs, aurora, ... }:

# x86 apps on the host in 4K page process trees (userpages), through Aurora's
# FEX or box64; see modules/hardware/apple-silicon.nix.
{
  lumpiasty.appleSilicon = {
    x86Emulation = true;
    userpagesPackage = aurora.packages.aarch64-linux.userpages;
    fexPackage = aurora.packages.aarch64-linux.fex;
    # Aurora's x86 Mesa (same commit as the host driver; nixpkgs' Mesa falls
    # back to llvmpipe on this kernel), patched to load nixpkgs' x86 libraries.
    x86Mesa = p: p.callPackage ../../../pkgs/aurora-mesa-x86 {
      # build natively, see the package
      inherit (pkgs) runCommand patchelf binutils-unwrapped;
      guestMesa = aurora.packages.x86_64-linux.fex-mesa;
    };

    # FEX by default. Chromium/CEF apps crash their helper processes under FEX
    # (FEX-Emu/FEX#5847, #5453, #2336), so those use box64.
    # teamspeak3 (pkgs/teamspeak3, QtWebEngine ~Chromium 87) works under FEX.
    x86Packages = p: [
      p.winbox4
      p.teamspeak3
      {
        package = p.teamspeak6-client;
        emu = "box";
        # Go's signal-based preemption crashes its Go parts under emulation
        env = [ "GODEBUG=asyncpreemptoff=1" ];
      }
      {
        package = p.spotify;
        emu = "box";
      }
    ];
  };
}
