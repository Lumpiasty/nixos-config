# Aurora's x86_64 guest Mesa (nixos-aurora's packages.x86_64-linux.fex-mesa),
# made usable by Nix-built x86 programs run through FEX on the host.
# The guest Mesa is built for a distribution rootfs (/usr/lib64, no store
# references), so its libraries get an RPATH to nixpkgs' x86 libraries and the
# ICD manifests absolute paths. It has to be from the same Mesa commit as the
# host driver: nixpkgs' Mesa can't drive the GPU on Aurora's kernel.
# Called with pkgsX86 for the libraries, but runCommand/patchelf/binutils from
# the host package set, so the build runs natively (patchelf and readelf
# handle any ELF architecture).
{ lib, runCommand, patchelf, binutils-unwrapped, guestMesa
, stdenv, libdrm, expat, libxcb, libx11, libxext, libxxf86vm, libxshmfence
, libxcb-keysyms, wayland, zlib, zstd, systemdLibs, libdisplay-info, elfutils }:
let
  libs = [
    stdenv.cc.cc.lib libdrm expat libxcb libx11 libxext libxxf86vm libxshmfence
    libxcb-keysyms wayland zlib zstd systemdLibs libdisplay-info elfutils
  ];
  rpath = lib.makeLibraryPath libs;
in
runCommand "aurora-mesa-x86-${builtins.substring 0 12 guestMesa.commit}" {
  nativeBuildInputs = [ patchelf binutils-unwrapped ];
  passthru = {
    inherit (guestMesa) commit;
    vulkanIcd = "aurora_icd.x86_64.json";
  };
} ''
  src=${guestMesa}/usr
  mkdir -p $out/lib $out/share/vulkan/icd.d $out/share/glvnd/egl_vendor.d
  cp -a $src/lib64/dri $src/lib64/gbm $out/lib/
  cp -a $src/lib64/lib{EGL_mesa,GLX_mesa,gbm,gallium,vulkan_aurora}*.so* $out/lib/
  chmod -R u+w $out/lib

  for f in $(find $out/lib -type f -name '*.so*'); do
    patchelf --set-rpath "$out/lib:${rpath}" "$f"
  done

  # every needed library must resolve (libc/libm come with the program)
  for f in $(find $out/lib -type f -name '*.so*'); do
    for so in $(readelf -d "$f" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'); do
      case $so in libc.so.6|libm.so.6) continue ;; esac
      found=
      for d in $out/lib ${lib.concatMapStringsSep " " (p: "${lib.getLib p}/lib") libs}; do
        [ -e "$d/$so" ] && found=1 && break
      done
      [ -n "$found" ] || { echo "$f: $so not found" >&2; exit 1; }
    done
  done

  sed "s#/usr/lib64/#$out/lib/#" $src/share/vulkan/icd.d/aurora_icd.x86_64.json \
    > $out/share/vulkan/icd.d/aurora_icd.x86_64.json
  sed "s#\"libEGL_mesa.so.0\"#\"$out/lib/libEGL_mesa.so.0\"#" \
    $src/share/glvnd/egl_vendor.d/50_mesa.json > $out/share/glvnd/egl_vendor.d/50_mesa.json
  grep -q "$out/lib/libvulkan_aurora.so" $out/share/vulkan/icd.d/aurora_icd.x86_64.json
  grep -q "$out/lib/libEGL_mesa.so.0" $out/share/glvnd/egl_vendor.d/50_mesa.json
''
