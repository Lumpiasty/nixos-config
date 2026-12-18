{ lib, pkgs, pkgsX86, memory, cpus, gpu ? false }:

# Run an x86_64 app in a throwaway full-system x86_64 VM (qemu-system-x86_64,
# TCG): a real x86 kernel, so none of the user-mode emulation issues (FEX
# syscall gaps, 16K host pages) apply. Much slower than muvm + FEX, and GL is
# software only (llvmpipe).
#
# - boots pkgsX86's kernel with a tiny busybox initrd, no disk image
# - host /nix/store is shared read-only over 9p, $HOME read-write
# - X11 and PulseAudio: socat bridges host sockets to 127.0.0.1 TCP ports,
#   the guest reaches them via qemu user networking as 10.0.2.2
# - the app runs as the calling user's uid; the VM powers off when it exits
let
  kernel = pkgsX86.linuxPackages.kernel;
  busybox = pkgsX86.busybox;
  mesa = pkgsX86.mesa;

  rootModules = [
    "virtio_pci"
    "virtio_net"
    "virtio_rng"
    "9pnet_virtio"
    "9p"
  ] ++ lib.optionals gpu [
    "virtio_gpu"
  ];

  modules = pkgs.makeModulesClosure {
    # modules live in a separate output of the nixpkgs kernel
    kernel = kernel.modules;
    firmware = kernel.modules;
    inherit rootModules;
    allowMissing = true;
  };

  fontsConf = pkgs.makeFontsConf {
    fontDirectories = with pkgs; [
      dejavu_fonts
      liberation_ttf
      noto-fonts
      noto-fonts-color-emoji
    ];
  };

  ninep = "trans=virtio,version=9p2000.L,msize=1048576";

  # gpu mode: an X server in the guest on the virtio-gpu (modesetting + glamor,
  # so clients get DRI3 and render on the host GPU via native context); xpra
  # forwards its windows to the host
  xorg = pkgsX86.xorg-server;
  xpraGuest = pkgsX86.xpra;
  xpraPort = 14500;
  xorgConf = pkgs.writeText "x86vm-xorg.conf" ''
    Section "ServerFlags"
      Option "AutoAddDevices" "false"
      Option "AutoEnableDevices" "false"
      Option "DontVTSwitch" "true"
    EndSection
    Section "Device"
      Identifier "gpu"
      Driver "modesetting"
      Option "kmsdev" "/dev/dri/card0"
      Option "AccelMethod" "glamor"
    EndSection
    Section "Screen"
      Identifier "screen"
      Device "gpu"
      SubSection "Display"
        Virtual 3840 2160
      EndSubSection
    EndSection
  '';
  mesaEnv = "LD_LIBRARY_PATH=${mesa}/lib LIBGL_DRIVERS_PATH=${mesa}/lib/dri GBM_BACKENDS_PATH=${mesa}/lib/gbm __EGL_VENDOR_LIBRARY_FILENAMES=${mesa}/share/glvnd/egl_vendor.d/50_mesa.json MESA_LOADER_DRIVER_OVERRIDE=asahi";

  init = pkgs.writeScript "x86vm-init" ''
    #!${busybox}/bin/sh
    export PATH=${busybox}/bin
    mount -t devtmpfs devtmpfs /dev
    mount -t proc proc /proc
    mount -t sysfs sysfs /sys
    # kmod modprobe: the modules are xz-compressed
    for m in ${lib.concatStringsSep " " rootModules}; do ${pkgsX86.kmod}/bin/modprobe $m; done
    ${lib.optionalString gpu ''
      # no udev: let the app user open the render node
      chmod 666 /dev/dri/* 2>/dev/null
      dmesg | grep -i -E "virtio_gpu|\\[drm\\]" > /dev/console
    ''}

    mkdir -p /nix/store /mnt/ctl /tmp /run /dev/shm /dev/pts /etc /bin
    # some programs (Xorg running xkbcomp, system(3)) need /bin/sh
    ln -s ${busybox}/bin/sh /bin/sh
    # the store is immutable, so aggressive caching is safe (and much faster)
    mount -t 9p -o ${ninep},cache=loose,ro store /nix/store
    mount -t 9p -o ${ninep} ctl /mnt/ctl
    mount -t tmpfs -o mode=1777 tmpfs /tmp
    mount -t tmpfs -o mode=755 tmpfs /run
    mount -t tmpfs -o mode=1777 tmpfs /dev/shm
    mount -t devpts devpts /dev/pts

    . /mnt/ctl/env
    mkdir -p "$VM_HOME"
    # cache=mmap: Chromium & co. need shared writable mmap in their profile dirs
    mount -t 9p -o ${ninep},cache=mmap home "$VM_HOME"
    mkdir -p "/run/user/$VM_UID"
    chown "$VM_UID:$VM_GID" "/run/user/$VM_UID"
    chmod 700 "/run/user/$VM_UID"

    ip link set lo up
    ip link set eth0 up
    ip addr add 10.0.2.15/24 dev eth0
    ip route add default via 10.0.2.2

    echo "root:x:0:0::/root:/bin/sh" > /etc/passwd
    echo "$VM_USER:x:$VM_UID:$VM_GID::$VM_HOME:${busybox}/bin/sh" >> /etc/passwd
    echo "root:x:0:" > /etc/group
    echo "users:x:$VM_GID:" >> /etc/group
    echo "127.0.0.1 localhost $VM_HOSTNAME" > /etc/hosts
    echo "nameserver 10.0.2.3" > /etc/resolv.conf
    # same hostname as the host: Chromium profile locks record it, and only
    # treat a lock as stale (dead pid) when the hostname matches
    echo "$VM_HOSTNAME" > /proc/sys/kernel/hostname
    cat /proc/sys/kernel/random/uuid | tr -d - > /etc/machine-id
    ln -s ${pkgs.cacert}/etc/ssl /etc/ssl
    [ -n "$VM_TZ" ] && ln -s ${pkgs.tzdata}/share/zoneinfo/$VM_TZ /etc/localtime
    ${lib.optionalString gpu ''
      mkdir -p /tmp/.X11-unix && chmod 1777 /tmp/.X11-unix
      env ${mesaEnv} ${xorg}/bin/Xorg :0 -config ${xorgConf} \
        -modulepath ${xorg}/lib/xorg/modules -logfile /tmp/Xorg.log \
        -noreset -nolisten tcp -novtswitch -sharevts vt1 > /dev/console 2>&1 &
      for i in $(seq 150); do [ -S /tmp/.X11-unix/X0 ] && break; sleep 0.2; done
      [ -S /tmp/.X11-unix/X0 ] || { echo "x86vm: Xorg failed"; cat /tmp/Xorg.log; } > /dev/console
      grep -i -E "glamor|EE\)" /tmp/Xorg.log > /dev/console
    ''}

    su -p -s ${pkgsX86.bash}/bin/bash "$VM_USER" -c /mnt/ctl/run < /dev/null > /dev/console 2>&1
    echo "x86vm: app exited with $?" > /dev/console
    sync
    poweroff -f
  '';

  initrd = pkgs.makeInitrd {
    contents = [
      { object = init; symlink = "/init"; }
      { object = "${modules}/lib"; symlink = "/lib"; }
    ];
  };

  qemu = pkgs.qemu;

  # Environment for the app inside the VM
  guestEnv = {
    FONTCONFIG_FILE = "${fontsConf}";
    LOCALE_ARCHIVE = "${pkgsX86.glibcLocales}/lib/locale/locale-archive";
    SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
    LD_LIBRARY_PATH = "${mesa}/lib";
    LIBGL_DRIVERS_PATH = "${mesa}/lib/dri";
    __GLX_VENDOR_LIBRARY_NAME = "mesa";
    __EGL_VENDOR_LIBRARY_FILENAMES = "${mesa}/share/glvnd/egl_vendor.d/50_mesa.json";
    # X over TCP: no shared memory with the host's X server
    QT_X11_NO_MITSHM = "1";
    QT_QPA_PLATFORM = "xcb";
  } // (if gpu then {
    # host GPU via virtio-gpu DRM native context (Mesa's asahi vDRM driver)
    MESA_LOADER_DRIVER_OVERRIDE = "asahi";
    GBM_BACKENDS_PATH = "${mesa}/lib/gbm";
    VK_DRIVER_FILES = "${mesa}/share/vulkan/icd.d/asahi_icd.x86_64.json";
  } else {
    # software GL in the guest
    LIBGL_ALWAYS_SOFTWARE = "1";
  });

  gpuArgs = lib.optionalString gpu
    "-device virtio-gpu-gl-pci,blob=on,hostmem=4G,drm_native_context=on";
  # egl-headless: GL context for virglrenderer without a qemu window
  displayArgs = if gpu then "-display egl-headless" else "-display none";

  launcher = exe: args: pkgs.writeShellScript "x86vm-launcher" ''
    set -eu
    PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.socat pkgs.xauth pkgs.gnused ]}:$PATH

    rt=''${XDG_RUNTIME_DIR:-/tmp}
    ctl=$(mktemp -d "$rt/x86vm.XXXXXX")
    logdir=''${XDG_CACHE_HOME:-$HOME/.cache}/x86vm
    mkdir -p "$logdir"
    name=$(basename "$0")
    log=$logdir/$name.log
    pids=()
    cleanup() { for p in "''${pids[@]}"; do kill "$p" 2>/dev/null || true; done; rm -rf "$ctl"; }
    trap cleanup EXIT

    # bridge a host unix socket to a free 127.0.0.1 port, sets $port
    # (not via $(...): the backgrounded socat would keep the pipe open)
    bridge() {
      local sock=$1 lo=$2 span=$3 i pid
      for i in $(seq 20); do
        port=$((lo + RANDOM % span))
        socat TCP-LISTEN:$port,bind=127.0.0.1,reuseaddr,fork UNIX-CONNECT:"$sock" \
          < /dev/null > /dev/null 2>&1 &
        pid=$!
        sleep 0.2
        if kill -0 $pid 2>/dev/null; then pids+=($pid); return; fi
      done
      echo "x86vm: no free port for $sock" >&2; exit 1
    }

    disp=''${DISPLAY#*:}; disp=''${disp%%.*}
    bridge /tmp/.X11-unix/X$disp 6100 800; xport=$port
    bridge "$rt/pulse/native" 20000 20000; pport=$port

    # The host X server's cookie, re-added for the display the guest connects to
    touch "$ctl/xauth"
    cookie=$(xauth -f "''${XAUTHORITY:-$HOME/.Xauthority}" list "$DISPLAY" 2>/dev/null \
      | sed -n 's/.*MIT-MAGIC-COOKIE-1  *//p' | head -n1)
    if [ -n "$cookie" ]; then
      xauth -f "$ctl/xauth" add "10.0.2.2:$((xport - 6000))" MIT-MAGIC-COOKIE-1 "$cookie"
    fi
    chmod 644 "$ctl/xauth"

    tz=$(readlink -f /etc/localtime 2>/dev/null | sed -n 's|.*/zoneinfo/||p')
    cat > "$ctl/env" <<EOF
    VM_USER=$(id -un)
    VM_UID=$(id -u)
    VM_GID=$(id -g)
    VM_HOME='$HOME'
    VM_TZ='$tz'
    VM_HOSTNAME=$(cat /proc/sys/kernel/hostname)
    EOF

    {
      echo "cd ~"
      ${lib.concatStrings (lib.mapAttrsToList (k: v: "echo export ${k}=${lib.escapeShellArg (lib.escapeShellArg v)}\n") guestEnv)}
      ${if gpu then ''
        echo "export DISPLAY=:0"
      '' else ''
        echo "export DISPLAY=10.0.2.2:$((xport - 6000)) XAUTHORITY=/mnt/ctl/xauth"
      ''}
      echo "export PULSE_SERVER=tcp:10.0.2.2:$pport"
      echo "export XDG_RUNTIME_DIR=/run/user/$(id -u) LANG=''${LANG:-C.UTF-8} TZ='$tz'"
      echo "export USER=$(id -un) LOGNAME=$(id -un) HOME='$HOME'"
    } > "$ctl/env.sh"

    {
      echo "#!${pkgsX86.bash}/bin/bash"
      echo ". /mnt/ctl/env.sh"
      printf 'exec ${pkgsX86.dbus}/bin/dbus-run-session --dbus-daemon=${pkgsX86.dbus}/bin/dbus-daemon --config-file=${pkgsX86.dbus}/share/dbus-1/session.conf -- %q' ${lib.escapeShellArg exe}
      for a in ${lib.escapeShellArgs args} "$@"; do printf ' %q' "$a"; done
      echo
    } > "$ctl/app"

    ${if gpu then ''
      # xpra serves the guest X display; random password, shared via ctl.
      # No video encoders: h264 etc. would be encoded by the emulated CPU
      head -c 24 /dev/urandom | od -A n -t x1 | tr -d ' \n' > "$ctl/xpra-pass"
      chmod 644 "$ctl/xpra-pass"
      {
        echo "#!${pkgsX86.bash}/bin/bash"
        echo ". /mnt/ctl/env.sh"
        echo "exec ${xpraGuest}/bin/xpra start :0 --use-display=yes --daemon=no \
          --bind-tcp=0.0.0.0:${toString xpraPort},auth=file,filename=/mnt/ctl/xpra-pass \
          --start-child=/mnt/ctl/app --exit-with-children=yes \
          --pulseaudio=no --speaker=off --microphone=off --webcam=no --mdns=no \
          --printing=no --file-transfer=no --notifications=no --systemd-run=no \
          --dbus-launch= --html=off --bell=no --video-encoders=none"
      } > "$ctl/run"
      xpport=$((30000 + RANDOM % 10000))
      nic="user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:$xpport-:${toString xpraPort}"
    '' else ''
      { echo "#!${pkgsX86.bash}/bin/bash"; echo "exec /mnt/ctl/app"; } > "$ctl/run"
      nic="user,model=virtio-net-pci"
    ''}
    chmod 755 "$ctl/run" "$ctl/app"

    echo "x86vm: starting $name, log in $log" >&2
    # qemu segfaults in the host Mesa driver while tearing down egl-headless
    # at exit; harmless, but would leave a core dump every time
    ulimit -c 0
    ${qemu}/bin/qemu-system-x86_64 \
      -machine q35 -accel tcg,thread=multi -cpu max \
      -smp ${toString cpus} -m ${memory} \
      -kernel ${kernel}/bzImage -initrd ${initrd}/initrd \
      -append "console=ttyS0 quiet panic=-1" \
      -nic "$nic" \
      -device virtio-rng-pci \
      -virtfs local,path=/nix/store,mount_tag=store,security_model=none,readonly=on \
      -virtfs local,path="$ctl",mount_tag=ctl,security_model=none \
      -virtfs local,path="$HOME",mount_tag=home,security_model=none \
      ${gpuArgs} ${displayArgs} -monitor none -serial file:"$log" \
      -no-reboot &
    qpid=$!
    pids+=($qpid)
    ${lib.optionalString gpu ''
      # attach the host's xpra client once the guest's server is up; retry
      # until the VM is gone (it powers off when the app exits)
      while kill -0 $qpid 2>/dev/null; do
        ${pkgs.xpra}/bin/xpra attach "tcp://127.0.0.1:$xpport" \
          --password-file="$ctl/xpra-pass" --speaker=off \
          --microphone=off --webcam=no --tray=no --notifications=no \
          --splash=no >> "$logdir/$name-xpra.log" 2>&1 || true
        sleep 2
      done
    ''}
    wait $qpid || true
  '';
in
# Wrap every bin/* of an x86 package to run in its own VM, carrying over
# share/ with .desktop files pointing at the wrappers (like the muvm wrapper).
# Takes a package, or { package; args; } to prepend arguments to every binary.
entry:
let
  # (a derivation has its own `args`, the builder's, so check explicitly)
  isPkg = lib.isDerivation entry;
  pkg = if isPkg then entry else entry.package;
  args = if isPkg then [ ] else entry.args;
in
pkgs.runCommand "${pkg.pname or pkg.name}-x86vm" { } ''
  mkdir -p $out/bin
  for f in ${pkg}/bin/*; do
    n=$(basename "$f")
    substitute ${launcher "@exe@" args} $out/bin/$n \
      --replace-fail "@exe@" "$f"
    chmod +x $out/bin/$n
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
''
