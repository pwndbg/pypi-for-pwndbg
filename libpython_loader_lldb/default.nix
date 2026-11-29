{
  stdenv,
  portableStdenv,
  patchelf,
  lib,
}:
# zig: Linux with glibc 2.28 (portable across old distros), macOS 11.0
portableStdenv.mkDerivation {
  pname = "libpython_loader_lldb";
  version = "1";

  src = ./libpython_loader.c;

  # Single C file, no configure/make needed
  dontUnpack = true;

  # macOS: zig's stdenv brings llvm-based `<prefix>install_name_tool` (cctools is Darwin-only)
  nativeBuildInputs = lib.optionals stdenv.hostPlatform.isLinux [ patchelf ];

  buildPhase =
    if stdenv.targetPlatform.isLinux then
      ''
        $CC -shared -fPIC -o libpython_loader_lldb.so $src -ldl \
            -Wl,--soname=libpython_loader_lldb.so \
            -Wl,--no-undefined
      ''
    else
      ''
        $CC -shared -o libpython_loader_lldb.dylib $src \
            -install_name libpython_loader_lldb.dylib
      '';

  installPhase = ''
    mkdir -p $out/lib
    ${
      if stdenv.targetPlatform.isLinux then
        ''
          patchelf --set-rpath '$ORIGIN' libpython_loader_lldb.so
          cp libpython_loader_lldb.so $out/lib/
        ''
      else
        ''
          ${portableStdenv.cc.targetPrefix}install_name_tool -add_rpath "@loader_path/" libpython_loader_lldb.dylib
          cp libpython_loader_lldb.dylib $out/lib/
        ''
    }
  '';

  dontStrip = false;
  dontFixup = true;
}
