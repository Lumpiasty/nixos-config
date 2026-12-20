{ config, lib, pkgs, ... }:

# Headless game streaming to Moonlight clients with Moonshine.
#
# Moonshine runs as a system service, so it is up as soon as the machine boots
# (e.g. after Wake-on-LAN), with nobody logged in. Each stream gets its own
# compositor at the client's resolution, so no monitor or dummy plug is needed.
#
# Pair a client: start pairing in Moonlight, then open
# http://<host>:47989/pin?uniqueid=<id> (Moonshine logs the full link when
# pairing starts) from any machine that can reach the host and enter
# the PIN there.
let
  cfg = config.lumpiasty.gameStreaming;
  user = "user";
  # Steam is installed through home-manager (home-modules/gaming.nix)
  steam = "/etc/profiles/per-user/${user}/bin/steam";

  # Plasma's systemd startup does not work in Moonshine's sandbox: its units
  # run without the stream's Wayland display and session bus. Start it the
  # classic way instead, as children of startplasma, for this session only:
  # a startkderc ahead of the system ones (~/.config/startkderc would still
  # win, so don't create one).
  plasmaNoSystemd = pkgs.writeTextDir "startkderc" ''
    [General]
    systemdBoot=false
  '';
  # Nested, KWin passes relative mouse motion (needed by any game that locks
  # the pointer) only while the host pointer is grabbed, toggled with Right
  # Ctrl, which a MacBook keyboard lacks. Patched to grab it while a client
  # has the pointer locked. Only the streamed session runs this build.
  kwinNested = pkgs.kdePackages.kwin.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./kwin-nested-auto-grab.patch ];
  });
  # Found on PATH by kwin_wayland_wrapper. Opens KWin's window at the stream's
  # size: started at its default size, the host compositor resizes it, and
  # the picture flickers.
  kwinAtStreamSize = pkgs.writeShellScriptBin "kwin_wayland" ''
    exec ${kwinNested}/bin/kwin_wayland "$@" \
      ''${MOONSHINE_CLIENT_WIDTH:+--width "$MOONSHINE_CLIENT_WIDTH"} \
      ''${MOONSHINE_CLIENT_HEIGHT:+--height "$MOONSHINE_CLIENT_HEIGHT"}
  '';
  streamedPlasma = pkgs.writeShellScript "streamed-plasma" (''
    export XDG_CONFIG_DIRS=${plasmaNoSystemd}''${XDG_CONFIG_DIRS:+:$XDG_CONFIG_DIRS}
    # /run/wrappers/bin/kwin_wayland gives KWin CAP_SYS_NICE, which it cannot
    # gain in the sandbox ("failed to inherit capabilities"): skip it
    export PATH=${kwinAtStreamSize}/bin:''${PATH//\/run\/wrappers\/bin:/}
    # Moonshine's Vulkan layer presents straight to its own compositor; in
    # here games present to the nested KWin (with it, Vulkan games fail:
    # vkCreateXlibSurfaceKHR: VK_ERROR_EXTENSION_NOT_PRESENT)
    unset ENABLE_FERRISCOPE_WSI
    export DISABLE_FERRISCOPE_WSI=1
  '' + lib.optionalString (cfg.vulkanDevice != null) ''
    # Moonshine's own GPU choice is not passed to applications: render KWin
    # and everything in the session on the GPU that encodes the stream
    export MESA_VK_DEVICE_SELECT=${cfg.vulkanDevice}!
    export DRI_PRIME=${cfg.vulkanDevice}
  '' + ''
    exec /run/current-system/sw/bin/startplasma-wayland
  '');
in
{
  config = lib.mkIf cfg.enable {
    # At boot Moonshine starts before the user's systemd instance (no
    # /run/user/<uid>) and before amdgpu is up (no Vulkan device), and with
    # upstream's 100 ms restart delay it hits the start limit within a second
    # and stays down. Retry every 5 s, without a limit, until both are ready.
    systemd.services."moonshine@${user}" = {
      startLimitIntervalSec = 0;
      serviceConfig.RestartSec = "5s";
    };

    services.moonshine = {
      enable = true;
      inherit user;

      # The ports are unauthenticated GameStream, not meant for untrusted
      # networks: only open them on the tailnet. On the LAN, connect over
      # Tailscale too (it goes direct), adding the host by name in Moonlight.
      firewallInterfaces = [ "tailscale0" ];

      # Hosts with more than one GPU: the Vulkan device to render and encode on
      environment = lib.mkIf (cfg.vulkanDevice != null) {
        MESA_VK_DEVICE_SELECT = "${cfg.vulkanDevice}!";
      };

      settings = {
        name = config.networking.hostName;
        # Dual-stack (the default is IPv4 only)
        address = "::";

        # Output goes to the journal (journalctl -u moonshine@user) instead
        # of being discarded, to see why an application fails to start
        application = map (app: { stdout = "journal"; stderr = "journal"; } // app) ([
          {
            title = "Steam Big Picture";
            command = [ steam "-steamos3" "steam://open/bigpicture" ];
            steam_integration = true;
          }
        ] ++ lib.optional config.lumpiasty.enablePlasma {
          # A Plasma session nested in Moonshine's compositor: KWin runs with
          # its Wayland backend, as a window of the stream. Best streamed
          # with nobody logged in to Plasma on the physical screen.
          title = "KDE Plasma";
          command = [ "${streamedPlasma}" ];
        });
      };
    };
  };
}
