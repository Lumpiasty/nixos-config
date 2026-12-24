{
  stdenv,
  fetchurl,
  unzip,
}:

# Minecraft 26.3 pins LWJGL 3.4.3, whose PrismLauncher metadata has no
# lwjgl-freetype-natives-linux-arm64 entry. This is the official LWJGL 3.4.3
# native library whose libfreetype.so matches the SHA1 expected by Mojang's
# lwjgl-freetype-3.4.3-mojang-2.15.0.3.jar.
stdenv.mkDerivation {
  pname = "lwjgl-freetype-natives-linux-arm64";
  version = "3.4.3";

  src = fetchurl {
    url = "https://build.lwjgl.org/release/3.4.3/bin/lwjgl-freetype/lwjgl-freetype-natives-linux-arm64.jar";
    hash = "sha256-sYy2IcepEWQyinnw551hQDAvE3AEGJr/CqJuosn5T50=";
  };

  nativeBuildInputs = [ unzip ];

  unpackPhase = ''
    runHook preUnpack
    unzip -q "$src"
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 linux/arm64/org/lwjgl/freetype/libfreetype.so "$out/lib/libfreetype.so"
    runHook postInstall
  '';

  meta = {
    description = "LWJGL FreeType native library for Linux ARM64";
    homepage = "https://www.lwjgl.org/";
    platforms = [ "aarch64-linux" ];
  };
}
