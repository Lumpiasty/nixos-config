{ config, lib, pkgs, modulesPath, ... }:
{
  config = lib.mkIf config.lumpiasty.gaming {
    # Steam on x86_64 needs the 32-bit driver/audio stack; on ARM64 Aurora's
    # Steam and FEX carry their x86 libraries themselves.
    hardware.graphics = {
      enable = true;
      enable32Bit = pkgs.stdenv.hostPlatform.isx86_64;
    };
    hardware.steam-hardware.enable = true;
    services.pulseaudio.support32Bit =
      pkgs.stdenv.hostPlatform.isx86_64 && config.services.pulseaudio.enable;
    services.pipewire.alsa.support32Bit =
      pkgs.stdenv.hostPlatform.isx86_64 && config.services.pipewire.alsa.enable;
    programs.gamemode = {
      enable = true;
      settings = {
        custom = {
          start = toString (pkgs.writeScript "gamemode-start" ''
            ${pkgs.libnotify}/bin/notify-send -a 'GameMode' 'GameMode started'
            ${pkgs.power-profiles-daemon}/bin/powerprofilesctl set performance
          '');
          end = toString (pkgs.writeScript "gamemode-end" ''
            ${pkgs.libnotify}/bin/notify-send -a 'GameMode' 'GameMode ended'
            ${pkgs.power-profiles-daemon}/bin/powerprofilesctl set balanced
          '');
        };
      };
    };
    users.users = {
      user = lib.mkIf config.lumpiasty.users.user {
        extraGroups = ["gamemode"];
      };
    };

    services.scx-loader = {
      enable = config.lumpiasty.scx;
      config.default_sched = "scx_cosmos";
    };
  };
}