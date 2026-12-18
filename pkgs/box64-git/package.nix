{ box64, fetchFromGitHub }:

# box64 master: 16K page support (Asahi) that 0.4.4 lacks, plus two missing
# glibc 2.43 symbols, which nixpkgs' x86 libraries already link against.
# Upstream the glibc patches; drop this once a release has them.
box64.overrideAttrs (old: {
  version = "0.4.5-unstable-2026-12-17";
  src = fetchFromGitHub {
    owner = "ptitSeb";
    repo = "box64";
    rev = "860de4ad24be101b1870a272bca6b0bb662d15bb";
    hash = "sha256-uTkvowug8jMrBod4z/z8MpP71xu3ArxtIaphblaCOZg=";
  };

  postPatch = ''
    # the Nix cc wrapper rejects -mcpu here (same fix as nixpkgs' box64)
    substituteInPlace CMakeLists.txt \
      --replace-fail 'ASMFLAGS  -pipe -mcpu=cortex-a76' 'ASMFLAGS  -pipe -march=armv8.5-a+fp16+dotprod'

    # glibc 2.43: new __memset_explicit_chk (used by gnutls)
    substituteInPlace src/wrapped/wrappedlibc_private.h \
      --replace-fail 'GO(__memset_chk, pFpiLL)' 'GO(__memset_chk, pFpiLL)
    GO(__memset_explicit_chk, pFpiLL)' \
      --replace-fail '//GOW(gets, ' 'GOM(gets, pFEp)'
    # glibc 2.43 no longer exports gets; old code (gcc's libssp) still links it
    substituteInPlace src/wrapped/wrappedlibc.c \
      --replace-fail 'EXPORT void* my_calloc(size_t n, size_t size)' 'EXPORT void* my_gets(x64emu_t* emu, char* s)
    {
        (void)emu;
        if(!fgets(s, 0x7fffffff, stdin)) return NULL;
        size_t l = strlen(s);
        if(l && s[l-1]==0x0a) s[l-1] = 0;
        return s;
    }
    EXPORT void* my_calloc(size_t n, size_t size)'
  '';

  # M1: Apple Silicon tuning (including the 16K page handling)
  cmakeFlags = [
    "-DNOGIT=ON"
    "-DM1=ON"
    "-DARM_DYNAREC=ON"
    "-DCMAKE_BUILD_TYPE=RelWithDebInfo"
  ];
  doCheck = false;
})
