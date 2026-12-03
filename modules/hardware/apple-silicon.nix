{ config, lib, pkgs, ... }:

# Apple Silicon (Asahi) extras on top of nixos-apple-silicon.
let
  cfg = config.lumpiasty.appleSilicon;

  # Native x86_64-linux package set. Store paths are shared with the muvm guest,
  # so x86 binaries (with their own x86 glibc etc.) run directly via FEX binfmt,
  # no x86 rootfs needed. Free packages are substituted from cache.nixos.org,
  # unfree ones must be built on an x86_64 builder (see nix.buildMachines).
  pkgsX86 = import pkgs.path {
    system = "x86_64-linux";
    config = config.nixpkgs.config;
  };

  # muvm's init links the host's (aarch64) /run/opengl-driver into the guest,
  # which x86 processes can't load, so point GL/Vulkan loaders at x86 Mesa.
  # It contains the asahi drivers, used over DRM native context inside the VM.
  mesaX86 = pkgsX86.mesa;
  muvmEnv = lib.concatMapStringsSep " " (e: "-e ${lib.escapeShellArg e}") [
    "LD_LIBRARY_PATH=${mesaX86}/lib"
    "LIBGL_DRIVERS_PATH=${mesaX86}/lib/dri"
    "GBM_BACKENDS_PATH=${mesaX86}/lib/gbm"
    "__GLX_VENDOR_LIBRARY_NAME=mesa"
    "__EGL_VENDOR_LIBRARY_FILENAMES=${mesaX86}/share/glvnd/egl_vendor.d/50_mesa.json"
    "VK_DRIVER_FILES=${mesaX86}/share/vulkan/icd.d/asahi_icd.x86_64.json"
  ];

  # Wrap every bin/* of an x86 package to run inside muvm, and carry over
  # share/ (icons etc.) with .desktop files pointing at the wrappers.
  wrapX86 = pkg: pkgs.runCommand "${pkg.pname or pkg.name}-muvm" { } ''
    mkdir -p $out/bin
    for f in ${pkg}/bin/*; do
      n=$(basename "$f")
      cat > "$out/bin/$n" <<EOF
    #!${pkgs.runtimeShell}
    exec ${pkgs.muvm}/bin/muvm ${muvmEnv} -- $f "\$@"
    EOF
      chmod +x "$out/bin/$n"
    done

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
in
{
  options.lumpiasty.appleSilicon = {
    x86Emulation = lib.mkEnableOption ''
      muvm + FEX for running x86/x86-64 apps (e.g. games). muvm boots a thin
      libkrun VM with a 4K page size kernel and DRM native context, where FEX is
      registered as binfmt handler. Usage: `muvm -- FEXBash` / `muvm -- <x86 binary>`
    '';

    x86Packages = lib.mkOption {
      type = lib.types.functionTo (lib.types.listOf lib.types.package);
      default = _: [ ];
      example = lib.literalExpression "p: [ p.teamspeak6-client p.spotify ]";
      description = ''
        x86_64-linux packages to install, wrapped to run inside muvm through FEX.
        Receives the x86_64-linux package set.
      '';
    };
  };

  config = lib.mkIf cfg.x86Emulation {
    environment.systemPackages = [ pkgs.muvm pkgs.fex ]
      ++ map wrapX86 (cfg.x86Packages pkgsX86);
    hardware.graphics.enable = true;
    # libkrun needs /dev/kvm
    users.users.user = lib.mkIf config.lumpiasty.users.user {
      extraGroups = [ "kvm" ];
    };
  };
}
