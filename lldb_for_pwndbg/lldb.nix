{
  lib,
  stdenv,
  portableStdenv,
  pkgsBuildHost,
  fetchFromGitHub,

  version,
  pypiVersion,
  monorepoSrc ? null,
  patches ? [ ],

  cmake,
  ninja,
  which,
  swig_4_5_0,

  # buildInputs:
  libedit-static,
  zlib-static,
  zstd-static,
  xz-static,
  ncurses-static,
  libxml2-static,
  libcurl-static,

  libcxx,
  python3,
  pkg-config,
}:
let

  # LLVM appends LLVM_VERSION_SUFFIX to liblldb's SOVERSION (e.g. liblldb.so.23.0git).
  # Derive it from `version` with the same rule wheel.nix uses to compute the name it
  # patches, so the two can't drift. Upstream defaults this to "git" on main and
  # "-rcN" on release candidates; pinning it keeps rc builds named like a final release.
  versionParts = builtins.splitVersion version;
  versionSuffix =
    if (builtins.length versionParts) >= 4 then (builtins.elemAt versionParts 3) else "";

  tblgen = pkgsBuildHost.callPackage ./tblgen.nix {
    inherit version monorepoSrc;
  };
in
# zig: Linux with forced glibc==2.28, macOS 11.0 (also cross-built from Linux)
portableStdenv.mkDerivation (finalAttrs: {
  pname = "lldb";
  inherit version;

  src = monorepoSrc;
  strictDeps = true;

  enableParallelBuilding = true;

  passthru = {
    pythonVersion = python3.pythonVersion;
    python = python3;
    pypiVersion = pypiVersion;
  };

  patches = [
    # temporary fix for: https://github.com/llvm/llvm-project/issues/155692
    ./patches/fix-apple-memory-mapping.patch
    ./patches/enable-debuginfod.patch
    ./patches/debuginfod-user-agent.patch
    # only ELF modules (macOS asked for every Mach-O module, the whole dyld shared cache)
    ./patches/debuginfod-elf-only.patch

    # Use pkg-config for curl to get transitive deps (openssl, nghttp2, etc.)
    ./patches/debuginfod-pkgconfig-curl.patch

    # todo: upstream changes?
    ./patches/lldb-fix-cross-python.patch

    # zig cc rejects --exclude-libs and --unresolved-symbols: version scripts for the
    # tools and the Python plugin, -z undefs for the plugin (details in the patch).
    ./patches/lldb-no-exclude-libs.patch

    # Let `expr` reach thread-local variables that only exist in the ELF
    # symbol table, e.g. glibc's `tcache` without debug info.
    ./patches/lldb-tls-symtab-variables.patch

    # Type annotations for the Python bindings (llvm-project c783125).
    # Guarded by `#if SWIG_VERSION >= 0x040500`, so it is a no-op until
    # nixpkgs ships swig >= 4.5.0 (currently 4.3.1).
    ./patches/lldb-python-type-annotations.patch


    # musl: commands after the first `script` were dropped (fflush on the input pipe)
    ./patches/lldb-no-fflush-input.patch
  ]
  ++ patches;

  # See: https://github.com/ziglang/zig-bootstrap/commit/451966c163c7a2e9769d62fd77585af1bc9aca4b
  # See: https://github.com/ziglang/zig/issues/18804#issue-2116892765
  postPatch =
    # zig's Mach-O linker has no -sectcreate; the driver's embedded Info.plist only gives the
    # binary a bundle identity, which lldb doesn't need with the system debugserver
    lib.optionalString stdenv.targetPlatform.isDarwin ''
      sed -i '/-sectcreate,__TEXT,__info_plist/d' lldb/tools/driver/CMakeLists.txt
    ''
    + lib.optionalString stdenv.targetPlatform.isAndroid ''
      # The Zig toolchain uses CMAKE_SYSTEM_NAME=Linux and supplies Bionic itself.
      # LLDB's headers select HostInfoAndroid via __ANDROID__.
      substituteInPlace lldb/source/Host/CMakeLists.txt \
        --replace-fail 'if (CMAKE_SYSTEM_NAME MATCHES "Android")' 'if (LLVM_HOST_TRIPLE MATCHES "android")'
      # We ship libedit on Android too.
      substituteInPlace lldb/include/lldb/Host/Editline.h \
        --replace-fail '#if !defined(_WIN32) && !defined(__ANDROID__)' '#if !defined(_WIN32)'
    ''
    + ''
      chmod -R a+w ../
      sed -i 's@add_clang_subdirectory(clang-shlib)@@g' ./clang/tools/CMakeLists.txt

      # others steps must execute from llvm directory
      cd llvm;
    '';

  nativeBuildInputs = [
    cmake
    which
    swig_4_5_0
    ninja
    pkg-config
  ];

  env = {
    # since py3.14 probably this is required for cross compilation
    _PYTHON_PROJECT_BASE = "${python3}";
  }
  // lib.optionalAttrs stdenv.targetPlatform.isAndroid {
    NIX_NO_SELF_RPATH = "1";
    NIX_LDFLAGS = "-z max-page-size=16384";
  }
  // lib.optionalAttrs stdenv.targetPlatform.isDarwin {
    # zig finds frameworks only through -F (zig/default.nix), so the SDK's framework headers
    # aren't system headers, and in C++ their `CF_ENUM`s trip clang's default-error
    # -Welaborated-enum-base (silenced in system headers)
    NIX_CFLAGS_COMPILE = "-Wno-error=elaborated-enum-base";
  };

  buildInputs = [
    zlib-static
    zstd-static
    xz-static
    ncurses-static
    libxml2-static
    libedit-static
    libcurl-static
    python3
  ];

  cmakeFlags = [
    (lib.cmakeFeature "LLVM_HOST_TRIPLE" "${stdenv.targetPlatform.config}")
    (lib.cmakeFeature "CMAKE_BUILD_TYPE" "RelWithDebInfo")
    (lib.cmakeFeature "LLVM_VERSION_SUFFIX" versionSuffix)
    # Covers both LLVM's generic crash handler message and lldb's own
    # (LLDB_BUG_REPORT_URL defaults to BUG_REPORT_URL).
    (lib.cmakeFeature "BUG_REPORT_URL" "https://github.com/pwndbg/pwndbg/issues")

    (lib.cmakeFeature "LLVM_TABLEGEN" "${tblgen}/bin/llvm-tblgen")
    (lib.cmakeFeature "CLANG_TABLEGEN" "${tblgen}/bin/clang-tblgen")
    (lib.cmakeFeature "LLDB_TABLEGEN_EXE" "${tblgen}/bin/lldb-tblgen")
    # lists the symbols liblldb exports for the dynamic script interpreter plugins; the
    # build tree's llvm-nm is a target binary
    (lib.cmakeFeature "LLVM_NM" "${pkgsBuildHost.llvm}/bin/llvm-nm")

    (lib.cmakeFeature "LLVM_ENABLE_PROJECTS" "clang;lldb")
    # (lib.cmakeFeature "LLVM_TARGETS_TO_BUILD" "AArch64")
    # AArch64;AMDGPU;ARM;AVR;BPF;Hexagon;Lanai;LoongArch;Mips;MSP430;NVPTX;PowerPC;RISCV;Sparc;SPIRV;SystemZ;VE;WebAssembly;X86;XCore
    (lib.cmakeFeature "LLVM_EXPERIMENTAL_TARGETS_TO_BUILD" "M68k;Xtensa")
    # ARC;CSKY;DirectX;M68k;SPIRV;Xtensa

    (lib.cmakeBool "LLDB_INCLUDE_TESTS" false)
    (lib.cmakeBool "LLVM_INCLUDE_TESTS" false)
    (lib.cmakeBool "CLANG_INCLUDE_TESTS" false)
    (lib.cmakeBool "LLVM_INCLUDE_EXAMPLES" false)
    (lib.cmakeBool "LLVM_INCLUDE_BENCHMARKS" false)
    (lib.cmakeBool "LLVM_INCLUDE_DOCS" false)
    (lib.cmakeBool "LLVM_ENABLE_RTTI" false)
    (lib.cmakeBool "CLANG_ENABLE_STATIC_ANALYZER" false)
    (lib.cmakeBool "CLANG_ENABLE_ARCMT" false)
    (lib.cmakeBool "LLVM_BUILD_TOOLS" false)
    (lib.cmakeBool "LLVM_BUILD_UTILS" false)
    (lib.cmakeBool "LLVM_INCLUDE_UTILS" false)
    (lib.cmakeBool "LLVM_BUILD_RUNTIMES" false)
    (lib.cmakeBool "LLVM_INCLUDE_RUNTIMES" false)
    (lib.cmakeBool "LLVM_ENABLE_OCAMLDOC" false)
    (lib.cmakeBool "LLVM_ENABLE_BINDINGS" false)

    # https://github.com/ziglang/zig/issues/22213#issuecomment-2540597445
    (lib.cmakeBool "CMAKE_C_LINKER_DEPFILE_SUPPORTED" false)
    (lib.cmakeBool "CMAKE_CXX_LINKER_DEPFILE_SUPPORTED" false)

    (lib.cmakeBool "LLVM_ENABLE_LTO" false)
    (lib.cmakeBool "LLDB_ENABLE_LUA" false)
    (lib.cmakeBool "LLDB_ENABLE_SWIG" true)
    (lib.cmakeBool "LLDB_ENABLE_PYTHON" true)
    (lib.cmakeBool "LLDB_ENABLE_PYTHON_LIMITED_API" true)

    # libc.so.6 Unable to initialize decompressor for section '.debug_abbrev'
    (lib.cmakeBool "LLVM_ENABLE_ZLIB" true)
    (lib.cmakeBool "LLVM_ENABLE_ZSTD" true)
    (lib.cmakeBool "LLDB_ENABLE_LZMA" true)

    (lib.cmakeBool "LLDB_ENABLE_LIBXML2" true)
    (lib.cmakeBool "LLDB_ENABLE_CURSES" true)
    (lib.cmakeBool "LLDB_ENABLE_LIBEDIT" true)

    # curl is needed for debuginfod, https://github.com/llvm/llvm-project/pull/70996
    # FORCE_ON makes cmake error out if curl is not found (vs silently disabling it).
    (lib.cmakeFeature "LLVM_ENABLE_CURL" "FORCE_ON")

    # liblldb doesn't link libpython: the Python script interpreter is a plugin
    # (liblldbPluginScriptInterpreterPython, also the `_lldb` module) built with the stable ABI
    # and undefined Python symbols; at startup liblldb dlopen's libpython (RTLD_GLOBAL) from
    # $LLDB_PYTHON_LIBRARY (set by lldb.py), then the plugin. On Android wheel.nix
    # adds a DT_NEEDED for libpython to the plugin so Bionic can resolve the API.
    (lib.cmakeBool "LLDB_ENABLE_DYNAMIC_SCRIPTINTERPRETERS" true)
    # no fallback to the build's libpython
    (lib.cmakeFeature "LLDB_PYTHON_RUNTIME_LIBRARY_BUILD_PATH" "")
    (lib.cmakeFeature "Python3_EXECUTABLE" "${python3.pythonOnBuildForHost.interpreter}")
    (lib.cmakeFeature "Python3_INCLUDE_DIR" "${python3}/include/python${python3.pythonVersion}")
    (lib.cmakeFeature "Python3_LIBRARY" "${python3}/lib/libpython${python3.pythonVersion}${stdenv.targetPlatform.extensions.library}")
  ]
  ++ lib.optionals stdenv.targetPlatform.isDarwin [
    (lib.cmakeBool "LLDB_USE_SYSTEM_DEBUGSERVER" true)

    # CoreFoundation, Foundation, Security, ... from the SDK zig uses; cmake's setup hook only
    # picks up -F from NIX_CFLAGS_COMPILE, not from inside the cc wrapper (no SDKROOT cross)
    (lib.cmakeFeature "CMAKE_FRAMEWORK_PATH" "${portableStdenv.cc.cc.darwinSdkroot}/System/Library/Frameworks")

    # lldb 23 ad-hoc signs the driver, but `xcrun codesign` does not exist in the
    # sandbox. CMAKE_CODESIGN is the command llvm_codesign runs, not a toggle, so
    # point it at a no-op; the identity itself cannot be cleared, as the driver's
    # CMakeLists forces it back to "-". wheel.nix rewrites the binary afterwards
    # anyway, which would invalidate a signature made here.
    (lib.cmakeFeature "CMAKE_CODESIGN" "true")
  ];

  ninjaFlags = [
    "lldb"
    "lldb-server"
  ];

  installPhase =
    (lib.optionalString stdenv.targetPlatform.isDarwin ''
      find ./bin/ -type f -exec ${portableStdenv.cc.targetPrefix}dsymutil {} \;
      find ./lib/ -type f -name "*.dylib" -exec ${portableStdenv.cc.targetPrefix}dsymutil {} \;
    '')
    + ''
      mkdir $out
      mv bin $out/
      mv lib $out/
    ''
    # The `_lldb` Python module has to be the plugin (it holds the SWIG wrapper), which upstream
    # symlinks; wheels can't hold symlinks and a copy would load the plugin twice. An empty
    # library depending on the plugin (Linux: DT_NEEDED added by wheel.nix): Python finds
    # PyInit__lldb in the dependency, PluginManager loads the same plugin by its own name.
    + ''
      echo "/* see lldb.nix */" > lldb-python-module.c
    ''
    + lib.optionalString stdenv.targetPlatform.isLinux ''
      $CC -shared -fPIC lldb-python-module.c -o $out/lib/lldb-python-module.so
    ''
    + lib.optionalString stdenv.targetPlatform.isDarwin ''
      $CC -shared lldb-python-module.c -o $out/lib/lldb-python-module.dylib \
        $out/lib/liblldbPluginScriptInterpreterPython.dylib
    '';

  doCheck = false;
  dontStrip = true;
})
