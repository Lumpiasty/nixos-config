{ prismlauncher-meta }:

[
  (final: prev:
    let
      inherit (final) lib;

      # Fail evaluation with `message` once `condition` becomes false, so an
      # override nixpkgs has caught up with gets removed.
      assertStillNeeded = condition: message: package:
        assert lib.assertMsg condition message;
        package;
    in
    {
      # Nested KWin auto-grabs the host pointer while a client has pointer lock
      # (for the streamed Plasma session in modules/system/game-streaming.nix).
      kwin-nested-auto-grab = final.callPackage ../pkgs/kwin-nested-auto-grab/package.nix { };

      # NetworkManager 1.57.4-dev: adds ipv4.clat (CLAT/464XLAT) needed for
      # IPv6-mostly. Used via networking.networkmanager.package — does not
      # replace pkgs.networkmanager globally. Remove once nixpkgs ships
      # networkmanager >= 1.59 stable.
      networkmanager-clat = assertStillNeeded
        (lib.versionOlder prev.networkmanager.version "1.59")
        "nixpkgs now ships NetworkManager ${prev.networkmanager.version} >= 1.59 — remove the override in overlays/pkgs.nix and pkgs/networkmanager-dev/ if the patches are no longer needed"
        (prev.callPackage ../pkgs/networkmanager-dev/package.nix { });

      # proton-vpn's Python project is proton-vpn-gtk-app; nixpkgs PR #607213
      # sets dontCheckPythonMetadata. Remove once that reaches our nixpkgs.
      proton-vpn = assertStillNeeded
        (!(prev.proton-vpn.dontCheckPythonMetadata or false))
        "nixpkgs now sets dontCheckPythonMetadata for proton-vpn — remove the override in overlays/pkgs.nix"
        (prev.proton-vpn.overrideAttrs (old: {
          dontCheckPythonMetadata = true;
        }));

      # devenv pins Nix 2.35, but nixComponents_git now uses libgit2 2.0
      # (for Nix 2.37), which Nix 2.35 doesn't compile against. Build it with
      # nixComponents_2_35 like upstream nixpkgs does.
      devenv =
        let
          fixed = prev.devenv.override {
            nixVersions = prev.nixVersions // {
              nixComponents_git = prev.nixVersions.nixComponents_2_35;
            };
          };
        in
        assertStillNeeded
          (fixed.drvPath != prev.devenv.drvPath)
          "nixpkgs now builds devenv against nixComponents_2_35 — remove the override in overlays/pkgs.nix"
          fixed;

      # mcp now serializes the OAuth client's issuer field, but fastmcp 3.4.7's
      # storage snapshot test doesn't expect it yet.
      pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
        (pythonFinal: pythonPrev: {
          fastmcp = assertStillNeeded
            (!((builtins.elem "test_storage_data_structure" (pythonPrev.fastmcp.disabledTests or [ ]))
              || pythonPrev.fastmcp.version != "3.4.7"))
            "nixpkgs fastmcp is updated or disables test_storage_data_structure — remove the override in overlays/pkgs.nix"
            (pythonPrev.fastmcp.overridePythonAttrs (old: {
              disabledTests = (old.disabledTests or [ ]) ++ [
                "test_storage_data_structure"
              ];
            }));
        })
      ];

      headset-battery-indicator = assertStillNeeded
        (!(prev ? headset-battery-indicator))
        "nixpkgs now ships headset-battery-indicator — compare versions and remove the local package in pkgs/headset-battery-indicator/ and overlay if it's caught up"
        (final.callPackage ../pkgs/headset-battery-indicator/package.nix { });

      # Removed from nixpkgs (qt5 webengine EOL); this one uses TeamSpeak's
      # bundled Qt.
      teamspeak3 =
        let
          # Ignore an upstream attribute that exists but fails to evaluate.
          inNixpkgs = (prev ? teamspeak3)
            && (builtins.tryEval (builtins.seq prev.teamspeak3 true)).success;
        in
        assertStillNeeded
          (!inNixpkgs)
          "nixpkgs provides teamspeak3 again — compare it with pkgs/teamspeak3/ and remove the override in overlays/pkgs.nix if it's no longer needed"
          (final.callPackage ../pkgs/teamspeak3/package.nix { });

      box64-git = assertStillNeeded
        (lib.versionOlder prev.box64.version "0.4.5")
        "nixpkgs now ships box64 ${prev.box64.version} >= 0.4.5 — remove the override in overlays/pkgs.nix and pkgs/box64-git/ if the 16K page and glibc fixes are no longer needed"
        (final.callPackage ../pkgs/box64-git/package.nix { });

      lwjgl-freetype-arm64 =
        let
          # PrismLauncher's metadata generator adds linux-arm64 natives for
          # LWJGL 3.4.3-mojang-2.15.0 (and other versions) via these patches.
          # Once it also covers 3.4.3-mojang-2.15.0.3 (the version Minecraft
          # 26.3 pins), the lwjgl-freetype workaround is obsolete.
          patches = builtins.fromJSON (builtins.readFile "${prismlauncher-meta}/meta/common/mojang-library-patches.json");

          targetsPinnedLwjgl = patch:
            builtins.elem "org.lwjgl:lwjgl-freetype:3.4.3-mojang-2.15.0.3" (patch.match or [ ]);

          providesLinuxArm64Native = library:
            builtins.match "org\\.lwjgl:lwjgl-freetype-natives-linux-arm64:.*" (library.name or "") != null
            && builtins.any (rule: (rule.os.name or "") == "linux-arm64") (library.rules or [ ]);

          metadataPatched = builtins.any (patch:
            targetsPinnedLwjgl patch
            && builtins.any providesLinuxArm64Native (patch.additionalLibraries or [ ])
          ) patches;
        in
        assertStillNeeded
          (!metadataPatched)
          "PrismLauncher metadata now patches lwjgl-freetype 3.4.3-mojang-2.15.0.3 with linux-arm64 natives — remove the lwjgl-freetype-arm64 override in overlays/pkgs.nix, the local package in pkgs/lwjgl-freetype-arm64/, and the JDK_JAVA_OPTIONS workaround in home-modules/gaming.nix"
          (final.callPackage ../pkgs/lwjgl-freetype-arm64/package.nix { });
    })
]
