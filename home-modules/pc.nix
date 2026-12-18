{ config, lib, pkgs, osConfig, ... }:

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
    ] ++ (if lib.meta.availableOn pkgs.stdenv.hostPlatform spotify
      then [ spotify ]
      # native client where the official one isn't available (aarch64);
      # x86 Spotify doesn't run under FEX
      else [ spotifast ]);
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