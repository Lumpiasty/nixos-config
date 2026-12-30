{ config, lib, pkgs, ... }:

# Keep containerlab's /etc/hosts entries across rebuilds: /etc/hosts points at
# a persistent file in /var/lib instead of a Nix-managed copy. On activation,
# the NixOS-generated entries are refreshed from networking.hosts/hostFiles
# while containerlab's marked blocks are carried over.
let
  persistentHosts = "/var/lib/nixos/hosts";
  baseHosts = pkgs.concatText "hosts" config.networking.hostFiles;
  keepClabBlocks = file: ''
    ${pkgs.gawk}/bin/awk '
      /^###### CLAB-.*-START ######$/ { buf = $0 "\n"; inblock = 1; next }
      inblock {
        buf = buf $0 "\n"
        if ($0 ~ /^###### CLAB-.*-END ######$/) {
          printf "%s", buf
          inblock = 0
          buf = ""
        }
      }
    ' ${file}
  '';
in
{
  config = lib.mkIf config.lumpiasty.pc {
    # /etc/hosts -> /etc/static/hosts -> store symlink -> persistent file.
    # Containerlab edits the file in place, so following the symlinks works.
    environment.etc.hosts.source = lib.mkForce (pkgs.runCommand "hosts-persistent" { } ''
      ln -s ${persistentHosts} $out
    '');

    system.activationScripts.hosts-persistent = {
      deps = [ "specialfs" ];
      text = ''
        mkdir -p ${builtins.dirOf persistentHosts}
        oldHosts=${persistentHosts}
        # Migrate containerlab blocks from the previous regular /etc/hosts.
        if [ ! -f "$oldHosts" ] && [ -f /etc/hosts ] && [ ! -L /etc/hosts ]; then
          oldHosts=/etc/hosts
        fi
        tmp=${persistentHosts}.tmp
        {
          cat ${baseHosts}
          if [ -f "$oldHosts" ]; then
            ${keepClabBlocks "$oldHosts"}
          fi
        } > "$tmp"
        chmod 0644 "$tmp"
        mv "$tmp" ${persistentHosts}
      '';
    };
    system.activationScripts.etc.deps = [ "hosts-persistent" ];
  };
}
