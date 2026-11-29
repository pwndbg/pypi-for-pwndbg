{
  stdenv,
  portableStdenv,
  patchelf,
  lib,
  llvmVersion ? "XX.X",
}:
# zig: Linux with glibc 2.28 (portable across old distros), macOS 11.0
portableStdenv.mkDerivation {
  pname = "liblldb_stub";
  version = llvmVersion;

  src = ./stub.c;

  # Single C file, no configure/make needed
  dontUnpack = true;

  # macOS: zig's stdenv brings llvm-based `<prefix>install_name_tool` (cctools is Darwin-only)
  nativeBuildInputs = lib.optionals stdenv.hostPlatform.isLinux [ patchelf ];

  buildPhase =
    if stdenv.targetPlatform.isLinux then
      ''
        cp ${./version.map} ./version.map
        substituteInPlace ./version.map \
          --replace-fail 'LLVM_VERSION' 'LLVM_${llvmVersion}'

        $CC -shared -fPIC -o liblldb_stub.so $src \
            -Wl,--soname=liblldb_stub.so \
            -Wl,--version-script=./version.map \
            -Wl,--no-undefined
      ''
    else
      ''
        cp ${./version.map} ./version.map
        substituteInPlace ./version.map \
          --replace-fail 'LLVM_VERSION' 'LLVM_${llvmVersion}'

        $CC -shared -o liblldb_stub.dylib $src \
            -install_name liblldb_stub.dylib
      '';

  installPhase = ''
    mkdir -p $out/lib
    ${
      if stdenv.targetPlatform.isLinux then
        ''
          patchelf --remove-rpath liblldb_stub.so
          cp liblldb_stub.so $out/lib/
        ''
      else
        ''
          cp liblldb_stub.dylib $out/lib/
        ''
    }
  '';

  dontStrip = false;
  dontFixup = true;
}
