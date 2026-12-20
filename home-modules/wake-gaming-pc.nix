{ config, lib, pkgs, osConfig, ... }:

# wake-gaming-pc: Wake-on-LAN gaming-pc through the MikroTik router (SSH,
# RouterOS /tool wol), then wait until it is ready to stream.
#
# Settings and secrets live in ~/.config/wake-gaming-pc/config, outside the
# Nix store; the first run writes a template there.
let
  wakeGamingPc = pkgs.writeShellApplication {
    name = "wake-gaming-pc";
    runtimeInputs = with pkgs; [ coreutils findutils openssh sshpass netcat ];
    text = ''
      config_file="''${XDG_CONFIG_HOME:-$HOME/.config}/wake-gaming-pc/config"

      if [ ! -e "$config_file" ]; then
        mkdir -p "$(dirname "$config_file")"
        (
          umask 077
          cat > "$config_file" <<'TEMPLATE'
      # wake-gaming-pc settings. KEY=value, one per line; not run as a script.

      # MAC address of gaming-pc's wired interface
      MAC=
      # MikroTik router: address, SSH port and login
      ROUTER=192.168.188.1
      ROUTER_PORT=22
      ROUTER_USER=
      # Leave empty to log in with SSH keys instead
      ROUTER_PASSWORD=
      # Router interface to send the magic packet on (e.g. bridge);
      # empty lets RouterOS choose
      INTERFACE=

      # Wait until this host answers on WAIT_PORT (47989: Moonshine on Linux,
      # Sunshine on Windows). Empty WAIT_HOST: don't wait.
      WAIT_HOST=gaming-pc
      WAIT_PORT=47989
      WAIT_TIMEOUT=180
      TEMPLATE
        )
        echo "Created $config_file: fill in MAC and the router login, then run again." >&2
        exit 1
      fi

      if [ -n "$(find "$config_file" -perm /077)" ]; then
        echo "Warning: $config_file is readable by others (chmod 600 it)" >&2
      fi

      MAC="" ROUTER="" ROUTER_PORT=22 ROUTER_USER="" ROUTER_PASSWORD="" INTERFACE=""
      WAIT_HOST="" WAIT_PORT=47989 WAIT_TIMEOUT=180
      while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ""|"#"*) continue ;; esac
        key=''${line%%=*}
        value=''${line#*=}
        # Allow optional quotes around the value
        case "$value" in
          \"*\") value=''${value#\"}; value=''${value%\"} ;;
          \'*\') value=''${value#\'}; value=''${value%\'} ;;
        esac
        case "$key" in
          MAC) MAC=$value ;;
          ROUTER) ROUTER=$value ;;
          ROUTER_PORT) ROUTER_PORT=$value ;;
          ROUTER_USER) ROUTER_USER=$value ;;
          ROUTER_PASSWORD) ROUTER_PASSWORD=$value ;;
          INTERFACE) INTERFACE=$value ;;
          WAIT_HOST) WAIT_HOST=$value ;;
          WAIT_PORT) WAIT_PORT=$value ;;
          WAIT_TIMEOUT) WAIT_TIMEOUT=$value ;;
          *) echo "Warning: unknown setting '$key' in $config_file" >&2 ;;
        esac
      done < "$config_file"

      if ! [[ "$MAC" =~ ^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$ ]]; then
        echo "MAC in $config_file is missing or not like AA:BB:CC:DD:EE:FF" >&2
        exit 1
      fi
      if [ -z "$ROUTER" ] || [ -z "$ROUTER_USER" ]; then
        echo "ROUTER and ROUTER_USER must be set in $config_file" >&2
        exit 1
      fi

      wol_command="/tool wol mac=$MAC"
      if [ -n "$INTERFACE" ]; then
        wol_command="$wol_command interface=\"$INTERFACE\""
      fi

      ssh_options=(
        -p "$ROUTER_PORT"
        -o ConnectTimeout=10
        -o StrictHostKeyChecking=accept-new
        # Not through a shared connection from the user's ssh config
        -o ControlMaster=no -o ControlPath=none
      )

      echo "Waking $MAC through $ROUTER..."
      if [ -n "$ROUTER_PASSWORD" ]; then
        # The password goes through the environment, not the command line
        SSHPASS=$ROUTER_PASSWORD sshpass -e ssh "''${ssh_options[@]}" \
          -o PubkeyAuthentication=no \
          -o PreferredAuthentications=password,keyboard-interactive \
          "$ROUTER_USER@$ROUTER" "$wol_command"
      else
        ssh "''${ssh_options[@]}" -o BatchMode=yes "$ROUTER_USER@$ROUTER" "$wol_command"
      fi
      echo "Magic packet sent."

      [ -n "$WAIT_HOST" ] || exit 0
      echo "Waiting for $WAIT_HOST:$WAIT_PORT (up to ''${WAIT_TIMEOUT}s)..."
      deadline=$(( $(date +%s) + WAIT_TIMEOUT ))
      until nc -z -w 2 "$WAIT_HOST" "$WAIT_PORT" 2>/dev/null; do
        if [ "$(date +%s)" -ge "$deadline" ]; then
          echo "$WAIT_HOST did not answer on port $WAIT_PORT within ''${WAIT_TIMEOUT}s" >&2
          exit 2
        fi
        sleep 2
      done
      echo "$WAIT_HOST is up and ready to stream."
    '';
  };
in
{
  config = lib.mkIf osConfig.lumpiasty.pc {
    home.packages = [ wakeGamingPc ];
  };
}
