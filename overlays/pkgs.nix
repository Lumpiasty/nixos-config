[
  (final: prev: {
    # NetworkManager 1.57.4-dev: adds ipv4.clat (CLAT/464XLAT) needed for IPv6-mostly.
    # Used via networking.networkmanager.package — does not replace pkgs.networkmanager globally.
    # Remove once nixpkgs ships networkmanager >= 1.59 stable.
    networkmanager-clat = assert final.lib.assertMsg
      (final.lib.versionOlder prev.networkmanager.version "1.59")
      "nixpkgs now ships NetworkManager ${prev.networkmanager.version} >= 1.59 — remove the override in overlays/pkgs.nix and pkgs/networkmanager-dev/ if the patches are no longer needed";
      prev.callPackage ../pkgs/networkmanager-dev/package.nix { };
    headset-battery-indicator = assert final.lib.assertMsg
      (!(prev ? headset-battery-indicator))
      "nixpkgs now ships headset-battery-indicator — compare versions and remove the local package in pkgs/headset-battery-indicator/ and overlay if it's caught up";
      final.callPackage ../pkgs/headset-battery-indicator/package.nix { };
    # Removed from nixpkgs (qt5 webengine EOL); this one uses TeamSpeak's bundled Qt
    teamspeak3 = final.callPackage ../pkgs/teamspeak3/package.nix { };
    box64-git = assert final.lib.assertMsg
      (final.lib.versionOlder prev.box64.version "0.4.5")
      "nixpkgs now ships box64 ${prev.box64.version} >= 0.4.5 — remove the override in overlays/pkgs.nix and pkgs/box64-git/ if the 16K page and glibc fixes are no longer needed";
      final.callPackage ../pkgs/box64-git/package.nix { };
    lwjgl-freetype-arm64 = final.callPackage ../pkgs/lwjgl-freetype-arm64/package.nix { };
  })
]
