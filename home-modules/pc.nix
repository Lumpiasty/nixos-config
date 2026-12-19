{ config, lib, pkgs, osConfig, ... }:

let
  # spotifast downloads Spotify's prebuilt Soloist player at runtime, a generic
  # Linux binary (/lib/ld-linux-*.so, glibc, libgcc_s, libatomic) that can't
  # run on NixOS directly. Run spotifast in an FHS environment, so Soloist (its
  # child) finds a real dynamic loader and libraries. Linux only: buildFHSEnv
  # doesn't exist on macOS, where spotifast runs as is.
  spotifast =
    if pkgs.stdenv.hostPlatform.isLinux then
      pkgs.buildFHSEnv {
        name = "spotifast";
        targetPkgs = p: [ p.spotifast p.stdenv.cc.cc.lib ];
        runScript = "spotifast";
        # .desktop file (Exec=spotifast, found on PATH) and icon
        extraInstallCommands = ''
          ln -s ${pkgs.spotifast}/share $out/share
        '';
      }
    else
      pkgs.spotifast;
in
{
  options.lumpiastyHome.enablePcApps = lib.mkEnableOption "Enable desktop apps for this account";

  config = lib.mkIf (config.lumpiastyHome.enablePcApps && osConfig.lumpiasty.pc) {
    home.packages = with pkgs; [
      vesktop
      inkscape
      qtpass
      signal-desktop
      transmission_4-qt
      thunderbird
      pwgen
      siyuan
      spotifast
    ];
    programs.librewolf.enable = true;

    # services.flatpak.remotes = [{
    #   name = "flathub"; location = "https://dl.flathub.org/repo/flathub.flatpakrepo";
    # }];
    # services.flatpak.packages = [
    #   # "org.onlyoffice.desktopeditors"
    # ];

    # Vesktop settings
    # Nope, TODO
    # home.file.vesktop = {
    #   enable = true;
    #   executable = false;
    #   source = ./Vencord/settings.json;
    #   target = ".config/Vencord/settings.json";
    # };
    # home.file.vesktopPlugins = {
    #   enable = true;
    #   executable = false;
    #   source = ./Vencord/settings/settings.json;
    #   target = ".config/vesktop/settings/settings.json";
    # };
  };
}