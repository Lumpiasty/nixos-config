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

  useMuvm = cfg.x86Runner == "muvm";

  # The host's /run/opengl-driver is aarch64 (muvm's init also links it into
  # the guest), which x86 processes can't load, so point GL/Vulkan loaders at
  # x86 Mesa: by default nixpkgs' with the asahi drivers, used over DRM native
  # context inside muvm; with userpages, it drives the GPU directly.
  mesaX86 = cfg.x86Mesa pkgsX86;
  mesaEnv = [
    "LD_LIBRARY_PATH=${mesaX86}/lib"
    "LIBGL_DRIVERS_PATH=${mesaX86}/lib/dri"
    "GBM_BACKENDS_PATH=${mesaX86}/lib/gbm"
    "__GLX_VENDOR_LIBRARY_NAME=mesa"
    "__EGL_VENDOR_LIBRARY_FILENAMES=${mesaX86}/share/glvnd/egl_vendor.d/50_mesa.json"
    "VK_DRIVER_FILES=${mesaX86}/share/vulkan/icd.d/${mesaX86.vulkanIcd or "asahi_icd.x86_64.json"}"
  ];
  # muvm only forwards a fixed set of host variables; inherit USER as some
  # wrappers need it (e.g. nixpkgs winbox4's winbox-migrate)
  muvmEnv = [ "USER" ] ++ mesaEnv;

  box64 = pkgs.box64-git;
  # box64 runs x86 libraries itself (from the Nix store) instead of swapping in
  # native ones, which it can't find on NixOS
  box64Env = [ "BOX64_NOBANNER=1" "BOX64_PREFER_EMULATED=1" ];

  # entries: a package, or { package; emu; env; args; }
  normalize = entry:
    if lib.isDerivation entry then { package = entry; emu = "fex"; env = [ ]; args = [ ]; }
    else entry;

  # Wrap every bin/* of an x86 package to run with 4K pages, and carry over
  # share/ (icons etc.) with .desktop files pointing at the wrappers.
  # - muvm: all launches (and steam-asahi) share one muvm VM, which always
  #   registers FEX as binfmt handler.
  # - userpages: on the host in a 4K page process tree (kernel with
  #   per-process page sizes), FEX started explicitly. FEX runs the app's own
  #   execs of x86 programs (and scripts) itself, without binfmt.
  # box64 apps are started through box64 explicitly; box64 then runs the
  # app's own execs of x86 programs itself.
  wrapX86 = entry:
    let
      e = normalize entry;
      env = (if useMuvm then muvmEnv else mesaEnv)
        ++ lib.optionals (e.emu == "box") box64Env ++ e.env;
      launch =
        if useMuvm then
          "${pkgs.muvm}/bin/muvm --emu=fex "
          + lib.concatMapStringsSep " " (v: "-e ${lib.escapeShellArg v}") env + " --"
        else
          "${cfg.userpagesPackage}/bin/userpages 4k ${pkgs.coreutils}/bin/env "
          + lib.escapeShellArgs env;
    in
    copyShare e.package (pkgs.runCommand "${e.package.pname or e.package.name}-x86" { } ''
      mkdir -p $out/bin
      for f in ${e.package}/bin/*; do
        n=$(basename "$f")
        cmd=$f
        ${if e.emu == "box" then ''
          # scripts (makeWrapper wrappers) are x86 bash scripts: run their interpreter
          if [ "$(head -c2 "$f")" = "#!" ]; then
            cmd="$(head -n1 "$f" | sed 's/^#! *//; s/ .*//') $f"
          fi
          cmd="${box64}/bin/box64 $cmd"
        '' else lib.optionalString (!useMuvm) ''
          cmd="${cfg.fexPackage}/bin/FEX $cmd"
        ''}
        cat > "$out/bin/$n" <<EOF
      #!${pkgs.runtimeShell}
      exec ${launch} $cmd ${lib.escapeShellArgs e.args} "\$@"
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
        description = "x86 emulator: FEX (muvm: the VM's binfmt handler; userpages: started explicitly), or box64, started explicitly.";
      };
    };
  });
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
        x86_64-linux packages to install, wrapped to run with 4K pages (see
        x86Runner) through FEX, or box64 with emu = "box".
        Entries are packages or { package; emu; env; args; }.
        Receives the x86_64-linux package set.
      '';
    };

    x86Runner = lib.mkOption {
      type = lib.types.enum [ "muvm" "userpages" ];
      default = "muvm";
      description = ''
        How x86Packages get 4K pages: inside muvm (host GPU via DRM native
        context), or on the host with `userpages 4k` (userpagesPackage),
        which needs a kernel with per-process page sizes (Aurora's).
      '';
    };

    userpagesPackage = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = "Package providing bin/userpages, for x86Runner = \"userpages\".";
    };

    fexPackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.fex;
      defaultText = lib.literalExpression "pkgs.fex";
      description = ''
        FEX installed on the host, and used by x86Runner = "userpages".
        (muvm uses its own.)
      '';
    };

    x86Mesa = lib.mkOption {
      type = lib.types.functionTo lib.types.package;
      default = p: p.mesa;
      defaultText = lib.literalExpression "p: p.mesa";
      description = ''
        x86_64 Mesa for x86Packages, given the x86_64-linux package set. Needs
        lib/, lib/dri, lib/gbm, share/glvnd/egl_vendor.d/50_mesa.json and a
        Vulkan ICD manifest named by passthru.vulkanIcd (default
        asahi_icd.x86_64.json). With userpages it drives the GPU directly, so
        it has to speak the running kernel's GPU interface.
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
  };

  config = lib.mkIf cfg.x86Emulation {
    assertions = [{
      assertion = useMuvm || cfg.userpagesPackage != null;
      message = "lumpiasty.appleSilicon.x86Runner = \"userpages\" needs userpagesPackage.";
    }];
    environment.systemPackages = [ cfg.fexPackage ]
      ++ lib.optional useMuvm pkgs.muvm
      ++ map wrapX86 (cfg.x86Packages pkgsX86)
      ++ map wrapX86Host (cfg.x86HostPackages pkgsX86);
    hardware.graphics.enable = true;
    # libkrun needs /dev/kvm
    users.users.user = lib.mkIf (useMuvm && config.lumpiasty.users.user) {
      extraGroups = [ "kvm" ];
    };
  };
}
