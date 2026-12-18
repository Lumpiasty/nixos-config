{ config, lib, pkgs, ... }:

# Apple Silicon (Asahi) extras on top of nixos-apple-silicon.
let
  cfg = config.lumpiasty.appleSilicon;

  # Native x86_64-linux package set. Store paths are shared with the muvm guest,
  # so x86 binaries (with their own x86 glibc etc.) run directly via FEX binfmt,
  # no x86 rootfs needed. Free packages are substituted from cache.nixos.org,
  # unfree ones are built locally under qemu binfmt (boot.binfmt.emulatedSystems).
  # Overlays are shared so local packages (e.g. teamspeak3) are available too.
  pkgsX86 = import pkgs.path {
    system = "x86_64-linux";
    config = config.nixpkgs.config;
    overlays = config.nixpkgs.overlays;
  };

  # muvm's init links the host's (aarch64) /run/opengl-driver into the guest,
  # which x86 processes can't load, so point GL/Vulkan loaders at x86 Mesa.
  # It contains the asahi drivers, used over DRM native context inside the VM.
  mesaX86 = pkgsX86.mesa;
  muvmEnv = lib.concatMapStringsSep " " (e: "-e ${lib.escapeShellArg e}") [
    # muvm only forwards a fixed set of host variables; inherit USER as some
    # wrappers need it (e.g. nixpkgs winbox4's winbox-migrate)
    "USER"
    "LD_LIBRARY_PATH=${mesaX86}/lib"
    "LIBGL_DRIVERS_PATH=${mesaX86}/lib/dri"
    "GBM_BACKENDS_PATH=${mesaX86}/lib/gbm"
    "__GLX_VENDOR_LIBRARY_NAME=mesa"
    "__EGL_VENDOR_LIBRARY_FILENAMES=${mesaX86}/share/glvnd/egl_vendor.d/50_mesa.json"
    "VK_DRIVER_FILES=${mesaX86}/share/vulkan/icd.d/asahi_icd.x86_64.json"
  ];

  box64 = pkgs.box64-git;
  # box64 runs x86 libraries itself (from the Nix store) instead of swapping in
  # native ones, which it can't find on NixOS
  box64Env = [ "BOX64_NOBANNER=1" "BOX64_PREFER_EMULATED=1" ];

  # entries: a package, or { package; emu; env; args; }
  normalize = entry:
    if lib.isDerivation entry then { package = entry; emu = "fex"; env = [ ]; args = [ ]; }
    else entry;

  # Wrap every bin/* of an x86 package to run inside muvm, and carry over
  # share/ (icons etc.) with .desktop files pointing at the wrappers.
  # All launches (and steam-asahi) share one muvm VM, which always registers
  # FEX as binfmt handler. box64 apps are started through box64 explicitly;
  # box64 then runs the app's own execs of x86 programs itself.
  wrapX86 = entry:
    let
      e = normalize entry;
      env = muvmEnv + " " + lib.concatMapStringsSep " " (v: "-e ${lib.escapeShellArg v}")
        (lib.optionals (e.emu == "box") box64Env ++ e.env);
    in
    copyShare e.package (pkgs.runCommand "${e.package.pname or e.package.name}-muvm" { } ''
      mkdir -p $out/bin
      for f in ${e.package}/bin/*; do
        n=$(basename "$f")
        cmd=$f
        ${lib.optionalString (e.emu == "box") ''
          # scripts (makeWrapper wrappers) are x86 bash scripts: run their interpreter
          if [ "$(head -c2 "$f")" = "#!" ]; then
            cmd="$(head -n1 "$f" | sed 's/^#! *//; s/ .*//') $f"
          fi
          cmd="${box64}/bin/box64 $cmd"
        ''}
        cat > "$out/bin/$n" <<EOF
      #!${pkgs.runtimeShell}
      exec ${pkgs.muvm}/bin/muvm --emu=fex ${env} -- $cmd ${lib.escapeShellArgs e.args} "\$@"
      EOF
        chmod +x "$out/bin/$n"
      done
    '');

  # Run every bin/* of an x86 package with box64 directly on the host (16K
  # pages, no VM). Scripts (e.g. makeWrapper wrappers) are x86 bash scripts:
  # box64 runs their interpreter, and follows the execs from there.
  wrapX86Host = entry:
    let e = normalize entry; in
    copyShare e.package (pkgs.runCommand "${e.package.pname or e.package.name}-box64" { } ''
      mkdir -p $out/bin
      for f in ${e.package}/bin/*; do
        n=$(basename "$f")
        interp=
        if [ "$(head -c2 "$f")" = "#!" ]; then
          interp=$(head -n1 "$f" | sed 's/^#! *//; s/ .*//')
        fi
        cat > "$out/bin/$n" <<EOF
      #!${pkgs.runtimeShell}
      export ${lib.escapeShellArgs (box64Env ++ e.env)}
      exec ${box64}/bin/box64 $interp $f ${lib.escapeShellArgs e.args} "\$@"
      EOF
        chmod +x "$out/bin/$n"
      done
    '');

  # Add share/ (icons etc.) of pkg to a wrapper package, with .desktop files
  # pointing at the wrappers.
  copyShare = pkg: wrapper: pkgs.runCommand wrapper.name { } ''
    cp -r ${wrapper} $out
    chmod -R u+w $out

    if [ -d ${pkg}/share ]; then
      mkdir -p $out/share
      for d in ${pkg}/share/*; do
        [ "$(basename "$d")" = applications ] || ln -s "$d" $out/share/
      done
      if [ -d ${pkg}/share/applications ]; then
        mkdir -p $out/share/applications
        for f in ${pkg}/share/applications/*.desktop; do
          sed "s#${pkg}/bin/#$out/bin/#g" "$f" > "$out/share/applications/$(basename "$f")"
        done
      fi
    fi
  '';

  entryType = withEmu: lib.types.either lib.types.package (lib.types.submodule {
    options = {
      package = lib.mkOption { type = lib.types.package; };
      env = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Extra environment, as VAR=value.";
      };
      args = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Arguments prepended to every binary of the package.";
      };
    } // lib.optionalAttrs withEmu {
      emu = lib.mkOption {
        type = lib.types.enum [ "fex" "box" ];
        default = "fex";
        description = "x86 emulator inside muvm: FEX (the VM's binfmt handler), or box64, started explicitly.";
      };
    };
  });

  # Full-system x86_64 VM wrapper, see x86-vm-wrapper.nix
  wrapX86Vm = import ./x86-vm-wrapper.nix {
    inherit lib pkgs pkgsX86;
    inherit (cfg.x86Vm) memory cpus gpu;
  };
in
{
  options.lumpiasty.appleSilicon = {
    x86Emulation = lib.mkEnableOption ''
      muvm + FEX for running x86/x86-64 apps (e.g. games). muvm boots a thin
      libkrun VM with a 4K page size kernel and DRM native context, where FEX is
      registered as binfmt handler. Usage: `muvm -- FEXBash` / `muvm -- <x86 binary>`
    '';

    x86Packages = lib.mkOption {
      type = lib.types.functionTo (lib.types.listOf (entryType true));
      default = _: [ ];
      example = lib.literalExpression ''
        p: [ p.winbox4 { package = p.teamspeak6-client; emu = "box"; } ]
      '';
      description = ''
        x86_64-linux packages to install, wrapped to run inside muvm (4K pages,
        host GPU via DRM native context) through FEX, or box64 with emu = "box".
        Entries are packages or { package; emu; env; args; }.
        Receives the x86_64-linux package set.
      '';
    };

    x86HostPackages = lib.mkOption {
      type = lib.types.functionTo (lib.types.listOf (entryType false));
      default = _: [ ];
      example = lib.literalExpression ''
        p: [ { package = p.spotify; args = [ "--disable-gpu" ]; } ]
      '';
      description = ''
        x86_64-linux packages to install, wrapped to run with box64 (git, see
        pkgs/box64-git) directly on the host: no VM, but 16K pages, which box64
        can only partly hide (e.g. Chromium's shared memory at 4K-aligned fixed
        addresses fails), and no x86 GPU driver. For what doesn't work in muvm.
        Entries are packages or { package; env; args; }.
        Receives the x86_64-linux package set.
      '';
    };

    x86VmPackages = lib.mkOption {
      type = lib.types.functionTo (lib.types.listOf (lib.types.either lib.types.package
        (lib.types.submodule {
          options.package = lib.mkOption { type = lib.types.package; };
          options.args = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "Arguments prepended to every binary of the package.";
          };
        })));
      default = _: [ ];
      example = lib.literalExpression ''
        p: [ p.teamspeak6-client { package = p.spotify; args = [ "--disable-gpu-watchdog" ]; } ]
      '';
      description = ''
        x86_64-linux packages to install, wrapped to run each in its own
        full-system x86_64 VM (qemu-system-x86_64, TCG). For apps that break
        under FEX (e.g. recent Chromium/CEF). Much slower, software GL only.
        Entries are packages or { package; args; }.
        Logs go to ~/.cache/x86vm/<binary>.log.
        Receives the x86_64-linux package set.
      '';
    };

    x86Vm = {
      memory = lib.mkOption {
        type = lib.types.str;
        default = "4G";
        description = "RAM for each x86VmPackages VM (qemu -m syntax).";
      };
      cpus = lib.mkOption {
        type = lib.types.ints.positive;
        default = 4;
        description = "vCPUs for each x86VmPackages VM.";
      };
      gpu = lib.mkEnableOption ''
        the host GPU in x86VmPackages VMs (experimental): virtio-gpu with DRM
        native context, an X server on it inside the guest, and xpra forwarding
        its windows to the host (logs in ~/.cache/x86vm/<binary>-xpra.log)
      '';
    };
  };

  config = lib.mkIf cfg.x86Emulation {
    environment.systemPackages = [ pkgs.muvm pkgs.fex ]
      ++ map wrapX86 (cfg.x86Packages pkgsX86)
      ++ map wrapX86Host (cfg.x86HostPackages pkgsX86)
      ++ map wrapX86Vm (cfg.x86VmPackages pkgsX86);
    hardware.graphics.enable = true;
    # libkrun needs /dev/kvm
    users.users.user = lib.mkIf config.lumpiasty.users.user {
      extraGroups = [ "kvm" ];
    };
  };
}
