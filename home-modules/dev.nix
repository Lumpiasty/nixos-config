{ config, lib, pkgs, osConfig, ... }:

let
  # Home Manager's enableMcpIntegration currently emits OpenCode's deprecated
  # flat `mcp.<name>` layout. Emit the V2 `mcp.servers` shape ourselves, keeping
  # Code Mode enabled for MCP tools; the codemode-tool-index plugin makes their
  # names and descriptions visible to the model immediately.
  opencodeMcpServer = server:
    if server.url != null then
      {
        type = "remote";
        inherit (server) url;
      }
      // lib.optionalAttrs (server.headers != { }) { inherit (server) headers; }
    else
      {
        type = "local";
        command = [ server.command ] ++ server.args;
      }
      // lib.optionalAttrs (server.env != { }) {
        environment = lib.hm.mcp.renderEnv (p: "{file:${p}}") server.env;
      };
in
{
  options.lumpiastyHome.dev = lib.mkEnableOption "Dev account";

  config = lib.mkIf (config.lumpiastyHome.dev && osConfig.lumpiasty.pc) {
    programs.git = {
      enable = true;
      lfs.enable = true;
      settings.user = {
        name = "Lumpiasty";
        email = "arek.dzski@gmail.com";
      };
    };

    programs.vscodium = {
      enable = true;
      profiles.default.extensions = with pkgs.vscode-extensions; [
        mkhl.direnv
        jnoortheen.nix-ide
        hashicorp.hcl
        ms-python.python
        ms-python.vscode-python-envs
        ms-python.debugpy
      ];
      argvSettings = {
        # https://github.com/microsoft/vscode/issues/262065#issue-3328712020
        disable-hardware-acceleration = osConfig.networking.hostName == "acer";
        # If not set, vscode errors out when starting with "argv.json incorrect"
        enable-crash-reporter = false;
      };
    };

    # Just a fixed-location executable that launches claude code
    # so we can point vscode's extenstion at it, not the nix store path
    # remove it once we configure vscode using nix
    home.file.".config/claude-code-wrapper" = {
      text = ''
        #!${pkgs.stdenv.shell}
        exec ${pkgs.claude-code}/bin/claude "$@"
      '';
      executable = true;
    };

    home.packages = with pkgs; [
      nil
      kubectl
      kubectx
      k9s
      kubectl
      kubernetes-helm
      xonsh
      gnumake
      docker
      docker-buildx
      proton-vpn
      devenv
      dig
      whois
      mtr
      codex
      claude-code
      dua
      sshfs
    ] ++ lib.filter (lib.meta.availableOn pkgs.stdenv.hostPlatform) [
      winbox4
    ];

    # SSH config
    programs.ssh = {
      enable = true;
      # evaluation warning: user profile: `programs.ssh` default values will be removed in the future.
      # Consider setting `programs.ssh.enableDefaultConfig` to false,
      # and manually set the default values you want to keep at
      # `programs.ssh.matchBlocks."*"`.
      enableDefaultConfig = false;

      settings."*" = {
        User = "root";
        ControlMaster = "auto";
        ControlPersist = "3600";
        ControlPath = lib.mkIf config.lumpiastyHome.linux "/run/user/%i/ssh-socket-%r@%h:%p";
        ServerAliveInterval = 20;
      };

      settings."github.com".User = "git";

      extraConfig = ''
        Include config_local
      '';
    };

    programs.direnv.enable = true;

    # Replace the default bash integration with our own
    # which can be disabled with the DISABLE_DIRENV environment variable
    # useful for VSCode's integrated terminal with direnv extension
    # so we don't apply the direnv hook twice
    # TODO: configure vscode to set DISABLE_DIRENV in the integrated terminal
    programs.direnv.enableBashIntegration = false;
    programs.bash.initExtra = (
      # Using `mkAfter` to make it more likely to appear after other
      # manipulations of the prompt.
      lib.mkAfter ''
        if [ -z "$DISABLE_DIRENV" ]; then
          eval "$(${lib.getExe config.programs.direnv.package} hook bash)"
        fi
      ''
    );

    programs.opencode = {
      enable = true;
      settings = {
        mcp.servers = lib.mapAttrs (_: opencodeMcpServer) config.programs.mcp.servers;
        providers.splash = {
          name = "Splash";
          package = "@opencode/ai/providers/openai-compatible";
          settings.baseURL = "http://100.96.188.75:8000/v1";
          compatibility.reasoningField = "reasoning_content";
          models.glimmer_1_5 = {
            name = "Muse Glimmer 1.5";
            limit.context = 1048576;
            capabilities = {
              tools = true;
              input = [ "text" "image" "pdf" ];
              output = [ "text" ];
              reasoning = {
                supported = true;
                effort = [ "low" "medium" "high" "xhigh" ];
              };
            };
          };
        };
      };
    };

    xdg.configFile."opencode/plugins/codemode-tool-index.ts".source =
      ./opencode/plugins/codemode-tool-index.ts;

    programs.mcp.enable = true;
    programs.mcp.servers = {
      github.url = "https://api.githubcopilot.com/mcp/";
      deepwiki.url = "https://mcp.deepwiki.com/mcp";
      kaneo.url = "https://kaneo.lumpiasty.xyz/api/mcp";
      nixos.command = lib.getExe pkgs.mcp-nixos;
    };
  };
}
