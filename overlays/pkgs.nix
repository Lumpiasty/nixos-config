{ bun2nix }:

[
  bun2nix.overlays.default
  (final: prev: {
    opencode-claude-auth = prev.callPackage ../pkgs/opencode-claude-auth { };
    opencode-antigravity-auth = final.callPackage ../pkgs/opencode-antigravity-auth { inherit (final) bun2nix; };
    # NetworkManager 1.57.4-dev: adds ipv4.clat (CLAT/464XLAT) needed for IPv6-mostly.
    # Used via networking.networkmanager.package — does not replace pkgs.networkmanager globally.
    # Remove once nixpkgs ships networkmanager >= 1.58 stable.
    networkmanager-clat = assert final.lib.assertMsg
      (final.lib.versionOlder prev.networkmanager.version "1.59")
      "nixpkgs now ships NetworkManager ${prev.networkmanager.version} >= 1.59 — remove the override in overlays/pkgs.nix and pkgs/networkmanager-dev/ if the patches are no longer needed";
      prev.callPackage ../pkgs/networkmanager-dev/package.nix { };
    headset-battery-indicator = final.callPackage ../pkgs/headset-battery-indicator/package.nix { };
    # Removed from nixpkgs (qt5 webengine EOL); this one uses TeamSpeak's bundled Qt
    teamspeak3 = final.callPackage ../pkgs/teamspeak3/package.nix { };
    box64-git = final.callPackage ../pkgs/box64-git/package.nix { };
    # TeamSpeak removed beta5.2 (nixpkgs' version) from their server; 5.3 also
    # needs json-glib. Remove once nixpkgs has caught up.
    teamspeak6-client = assert final.lib.assertMsg
      (prev.teamspeak6-client.version == "6.0.0-beta5.2")
      "nixpkgs now ships teamspeak6-client ${prev.teamspeak6-client.version}, remove the override in overlays/pkgs.nix";
      prev.teamspeak6-client.overrideAttrs (old: rec {
        version = "6.0.0-beta5.3";
        src = final.fetchurl {
          url = "https://files.teamspeak-services.com/pre_releases/client/${version}/teamspeak-client.tar.xz";
          hash = "sha256-huSjPe8suSKbhvvaNLsRKYVfu76YcM6oIUGZFL83jTU=";
        };
        propagatedBuildInputs = old.propagatedBuildInputs ++ [ final.json-glib ];
      });
  })
]
