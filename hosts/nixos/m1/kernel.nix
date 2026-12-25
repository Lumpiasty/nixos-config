{ config, lib, pkgs, nix-cachyos-kernel, ... }:

# Aurora's kernel (user4k=on, userpages) with ZFS built against it.
let
  kernel = config.aurora.hardware.packages.kernel;
  # The kernel is built with the EFI stub but doesn't declare
  # features.efiBootStub, which systemd-boot asserts on.
  auroraKernel =
    assert lib.assertMsg ((kernel.config.CONFIG_EFI_STUB or "n") == "y")
      "Aurora kernel lacks CONFIG_EFI_STUB, systemd-boot can't start it";
    kernel // { features = (kernel.features or { }) // { efiBootStub = true; }; };
in
{
  # linuxPackagesFor ignores boot.kernelPatches
  assertions = [{
    assertion = config.boot.kernelPatches == [ ];
    message = "m1 uses Aurora's kernel as is: boot.kernelPatches would be ignored.";
  }];

  # mkForce: nixos-apple-silicon sets the Asahi kernel at normal priority.
  # Upstream ZFS often lags the kernel, so build CachyOS's ZFS fork against
  # it. That flake only exposes x86_64-linux outputs, so call its zfs-cachyos
  # expression directly. The kernel is built with clang + BTF, which ZFS needs
  # help with:
  # - modules' BTF step (gen-btf.sh) needs llvm-objcopy on PATH;
  # - the kernel's make flags carry CC=<unwrapped clang> (no libc headers),
  #   which would also compile ZFS userspace; modules get KERNEL_CC anyway.
  boot.kernelPackages = lib.mkForce
    ((pkgs.linuxPackagesFor auroraKernel).extend (final: prev: {
      zfs_cachyos = (final.callPackage "${nix-cachyos-kernel}/zfs-cachyos" {
        # the package only uses inputs.nixpkgs to locate zfs/generic.nix
        inputs.nixpkgs.outPath = pkgs.path;
        variant = "linux-cachyos";
      }).overrideAttrs (old: {
        nativeBuildInputs = old.nativeBuildInputs
          ++ [ pkgs."llvmPackages_${lib.versions.major kernel.stdenv.cc.version}".llvm ];
        makeFlags = builtins.filter (flag: !(lib.hasPrefix "CC=" flag)) old.makeFlags;
        # kmodigest's signature is appended after the ELF; strip rewrites
        # modules and drops it, which the kernel image's verify-modules rejects.
        stripExclude = (old.stripExclude or [ ]) ++ [ "*.ko" ];
      });
    }));
  boot.supportedFilesystems.zfs = true;
  boot.zfs.package = config.boot.kernelPackages.zfs_cachyos;
  # Prompt for the pool passphrase in initrd
  boot.zfs.requestEncryptionCredentials = true;

  # nixpkgs' aggregateModules merges a .ko.cer for every module outside
  # modules.order; the kernel ships extra/apfs.ko without one (its
  # modules.cer is empty and signatures aren't enforced), so supply an empty one.
  boot.extraModulePackages = [
    (pkgs.runCommand "aurora-apfs-cer" { } ''
      install -Dm444 /dev/null \
        $out/lib/modules/${config.boot.kernelPackages.kernel.modDirVersion}/extra/apfs.ko.cer
    '')
  ];
}
