{ config, lib, pkgs, osConfig, ... }:

let
  # https://raw.githubusercontent.com/flightlessmango/MangoHud/master/data/MangoHud.conf
  mangohudConfig = pkgs.writeText "mangohud.conf" ''
    fps_limit=0,60,90,120,240
    preset=3,5
  '';

  mangohudPresets = pkgs.writeText "mangohud-preset.conf" ''
    [preset 5]
    gpu_stats
    gpu_temp
    gpu_core_clock
    gpu_power

    cpu_stats
    cpu_temp
    cpu_mhz
    cpu_power

    vram
    gpu_mem_clock

    ram
    swap
    
    battery
    battery_watt
    fps
    frametime
    frame_timing
    show_fps_limit
    network

    io_read
    io_write
  '';

  # nixpkgs' Lutris, Steam and Bottles are x86_64-only. Steam is installed on
  # both architectures here: Aurora's native ARM64 client on Apple Silicon
  # (configured in modules/hardware/aurora.nix), nixpkgs' wrapped client on
  # x86_64.
  isX86Linux = pkgs.stdenv.hostPlatform.isLinux && pkgs.stdenv.hostPlatform.isx86_64;

  steamPackage =
    if pkgs.stdenv.hostPlatform.isAarch64
    then osConfig.lumpiasty.appleSilicon.steamPackage
    else pkgs.steam.override {
      extraPkgs = pkgs': with pkgs'; [ mangohud gamescope ];
    };

in {
  options.lumpiastyHome.gaming = lib.mkEnableOption "Gaming account";

  config = lib.mkIf config.lumpiastyHome.gaming {
    xdg.configFile."MangoHud/MangoHud.conf".source = mangohudConfig;
    xdg.configFile."MangoHud/presets.conf".source = mangohudPresets;

    programs.lutris = lib.mkIf isX86Linux {
      enable = true;
      extraPackages = with pkgs; [
        mangohud
        gamescope
      ];
    };
    home.packages = with pkgs;
      [
        (prismlauncher.overrideAttrs (final: prev: {
          qtWrapperArgs = prev.qtWrapperArgs ++ [
            "--prefix XDG_DATA_DIRS : ${mangohud}/share"
          ] ++ lib.optionals (pkgs.stdenv.hostPlatform.isLinux && pkgs.stdenv.hostPlatform.isAarch64) [
            # Minecraft 26.3's LWJGL 3.4.3 metadata is missing the linux-arm64
            # freetype native jar; point LWJGL at the matching official library.
            "--set" "JDK_JAVA_OPTIONS"
            "-Dorg.lwjgl.freetype.libname=${lwjgl-freetype-arm64}/lib/libfreetype.so"
          ];
        }))
        steamPackage
      ]
      ++ lib.optionals isX86Linux [
        bottles
      ];
  };
}