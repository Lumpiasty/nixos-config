{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  makeWrapper,
  makeDesktopItem,
  copyDesktopItems,
  alsa-lib,
  dbus,
  expat,
  fontconfig,
  freetype,
  glib,
  krb5,
  lcms2,
  libevent,
  libice,
  libsm,
  libxml2_13,
  libxslt,
  pciutils,
  libdrm,
  libgbm,
  libglvnd,
  libpulseaudio,
  libxkbcommon,
  libx11,
  libxcb,
  libxcb-cursor,
  libxcb-image,
  libxcb-keysyms,
  libxcb-render-util,
  libxcb-util,
  libxcb-wm,
  libxcomposite,
  libxcursor,
  libxdamage,
  libxext,
  libxfixes,
  libxi,
  libxkbfile,
  libxrandr,
  libxrender,
  libxscrnsaver,
  libxshmfence,
  libxtst,
  nspr,
  nss,
  zlib,
}:

# TeamSpeak 3 client using the Qt5 (incl. QtWebEngine) bundled by TeamSpeak.
# nixpkgs dropped teamspeak3 because it built against the EOL qt5 webengine;
# using the bundled copy avoids compiling it.
stdenv.mkDerivation (finalAttrs: {
  pname = "teamspeak3";
  version = "3.6.2";

  src = fetchurl {
    url = "https://files.teamspeak-services.com/releases/client/${finalAttrs.version}/TeamSpeak3-Client-linux_amd64-${finalAttrs.version}.run";
    hash = "sha256-WfEQQ4lxoj+QSnAOfdCoEc+Z1Oa5dbo6pFli1DsAZCI=";
  };

  # The .run is a makeself archive: a shell header followed by a gzipped tar.
  # Extract the payload without executing the installer script.
  unpackPhase = ''
    runHook preUnpack
    skip=$(grep -a -m1 '^skip=' "$src" | grep -o '[0-9]\+')
    mkdir source
    tail -n +$((skip + 1)) "$src" | tar -xz -C source
    runHook postUnpack
  '';
  sourceRoot = "source";

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
    copyDesktopItems
  ];

  buildInputs = [
    alsa-lib
    dbus
    expat
    fontconfig
    freetype
    glib
    krb5
    lcms2
    libevent
    libice
    libsm
    # QtWebEngine wants libxml2.so.2 (pre-2.14 soname). libxslt can't be built
    # against 2.13 anymore, so it brings its own libxml2; XSLT is hardly used.
    libxml2_13
    libxslt
    pciutils
    libdrm
    libgbm
    libglvnd
    libpulseaudio
    libxkbcommon
    libx11
    libxcb
    libxcb-cursor
    libxcb-image
    libxcb-keysyms
    libxcb-render-util
    libxcb-util
    libxcb-wm
    libxcomposite
    libxcursor
    libxdamage
    libxext
    libxfixes
    libxi
    libxkbfile
    libxrandr
    libxrender
    libxscrnsaver
    libxshmfence
    libxtst
    nspr
    nss
    stdenv.cc.cc.lib
    zlib
  ];

  # dlopened: libGL (use the system libglvnd rather than the bundled stub) and
  # libpulse (without it TS3 reports "PulseAudio not present" and falls back to ALSA)
  runtimeDependencies = [
    libglvnd
    libpulseaudio
  ];

  dontConfigure = true;
  dontBuild = true;

  desktopItems = [
    (makeDesktopItem {
      name = "teamspeak3";
      exec = "ts3client";
      icon = "teamspeak3";
      desktopName = "TeamSpeak 3";
      comment = "TeamSpeak Voice Communication Client";
      categories = [
        "Audio"
        "AudioVideo"
        "Chat"
        "Network"
      ];
    })
  ];

  installPhase = ''
    runHook preInstall

    # updater, installer leftovers, own launcher and the bundled libGL stub
    rm -rf update package_inst ts3client_runscript.sh libGL.so
    # Wayland plugins need a Qt5 Wayland client lib TeamSpeak doesn't ship (we
    # run on xcb); the webp plugin wants libwebp.so.6, older than nixpkgs'
    rm -f platforms/libqwayland-* imageformats/libqwebp.so

    mkdir -p $out/share/teamspeak3 $out/bin $out/share/icons/hicolor/256x256/apps
    cp -a . $out/share/teamspeak3/
    cp styles/default/logo-128x128.png $out/share/icons/hicolor/256x256/apps/teamspeak3.png || true

    # mirrors ts3client_runscript.sh
    makeWrapper $out/share/teamspeak3/ts3client_linux_amd64 $out/bin/ts3client \
      --chdir $out/share/teamspeak3 \
      --set QTDIR . \
      --set QT_PLUGIN_PATH $out/share/teamspeak3 \
      --prefix LD_LIBRARY_PATH : $out/share/teamspeak3 \
      --set-default QT_QPA_PLATFORM xcb \
      --set-default QTWEBENGINE_DISABLE_SANDBOX 1

    runHook postInstall
  '';

  meta = {
    description = "TeamSpeak 3 voice communication client (bundled Qt)";
    homepage = "https://teamspeak.com/";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "ts3client";
  };
})
