{ config, lib, pkgs, ... }:

# `reboot-to-windows`: boot Windows once (EFI BootNext), then reboot. The next
# boot after that goes back to the normal boot order.
#
# The work happens in a root service that the user may start without a
# password (polkit), not through sudo: setuid does not work in Moonshine's
# sandbox, where this is run from the streamed desktop.
let
  cfg = config.lumpiasty.rebootToWindows;

  setBootNext = pkgs.writeShellApplication {
    name = "reboot-to-windows-service";
    runtimeInputs = [ pkgs.efibootmgr pkgs.gnused pkgs.systemd ];
    text = ''
      # Looked up by label: firmware updates can renumber the entries
      entry=$(efibootmgr | sed -n 's/^Boot\([0-9A-Fa-f]\{4\}\)\*\? \+${cfg.entryLabel}\b.*/\1/p' | head -n1)
      if [ -z "$entry" ]; then
        echo "No EFI boot entry labelled '${cfg.entryLabel}'" >&2
        exit 1
      fi
      efibootmgr --bootnext "$entry"
      systemctl reboot --no-block
    '';
  };

  rebootToWindows = pkgs.writeShellScriptBin "reboot-to-windows" ''
    exec ${pkgs.systemd}/bin/systemctl start reboot-to-windows.service
  '';
in
{
  options.lumpiasty.rebootToWindows = {
    enable = lib.mkEnableOption "the reboot-to-windows command (EFI BootNext)";
    entryLabel = lib.mkOption {
      type = lib.types.str;
      default = "Windows Boot Manager";
      description = "Label of the EFI boot entry to boot once, as `efibootmgr` lists it.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      rebootToWindows
      (pkgs.makeDesktopItem {
        name = "reboot-to-windows";
        desktopName = "Reboot to Windows";
        comment = "Boot Windows once, then back to the default";
        exec = "reboot-to-windows";
        icon = "system-reboot";
        categories = [ "System" ];
      })
    ];

    systemd.services.reboot-to-windows = {
      description = "Boot Windows once and reboot";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe setBootNext;
      };
    };

    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") == "reboot-to-windows.service" &&
            action.lookup("verb") == "start" &&
            subject.isInGroup("wheel")) {
          return polkit.Result.YES;
        }
      });
    '';
  };
}
