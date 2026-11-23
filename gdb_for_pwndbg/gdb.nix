{
  version,
  pypiVersion,
  src,

  lib,
  stdenv,
  portableStdenv,
  targetPackages,
  pkgsBuildHost,

  # Build time
  fetchurl,
  pkg-config,
  texinfo,
  perl,
  bison,
  flex,
  gettext,
  buildPackages,

  # buildInputs:
  libiconv-static,
  zlib-static,
  zstd-static,
  xz-static,
  expat-static,
  ncurses-static,
  gmp-static,
  mpfr-static,
  libipt-static,
  sourceHighlight-static,

  breakpointHook,
  # null: build without Python (iOS, for now)
  python3,
  libcxx,
  bintools,
  libdebuginfod-zig-static,

  # iOS
  macos-sdk-headers,

  safePaths ? [
    # $debugdir:$datadir/auto-load are whitelisted by default by GDB
    "$debugdir"
    "$datadir/auto-load"
  ],
}:
let
  withPython = python3 != null;
  # Jailbroken iOS, built with zig (see flake.nix `pkgsIos`). configure is told the host is
  # aarch64-apple-darwin, so the native Darwin target from patches/aarch64-darwin is used.
  isiOS = stdenv.hostPlatform.isiOS;
  # Android (Bionic), built with zig (see flake.nix `pkgsAndroid`)
  isAndroid = stdenv.hostPlatform.isAndroid;
  # macOS/iOS built on another OS: nixpkgs' cctools can't be built there
  crossDarwin = stdenv.hostPlatform.isDarwin && !stdenv.buildPlatform.isDarwin;
  iosHost = "aarch64-apple-darwin21";

  # The iPhoneOS SDK leaves out headers gdb's darwin-nat needs (sys/ptrace.h, libproc.h,
  # sys/proc_info.h, curses.h, ...); they come from the macOS SDK via -idirafter, i.e. only when
  # the iOS SDK doesn't have them. Its libSystem exports all those functions.
  iosShim = buildPackages.runCommand "gdb-ios-shim-include" { } ''
    mkdir -p $out/mach
    # iOS's own mach_vm.h is just `#error mach_vm.h unsupported.` The macOS one also declares
    # mach_vm_range_create(), with types (macOS 14's mach/vm_types.h) the iPhoneOS SDK may lack;
    # repeating an identical typedef is fine where it does have them.
    {
      echo '#include <stdint.h>'
      echo '#include <mach/vm_types.h>'
      echo 'typedef uint32_t mach_vm_range_flavor_t;'
      echo 'typedef uint8_t *mach_vm_range_recipes_raw_t;'
      cat ${macos-sdk-headers}/usr/include/mach/mach_vm.h
    } >$out/mach/mach_vm.h
    # system() & co. exist in iOS's libSystem but are marked __IOS_PROHIBITED, which some SDKs
    # define unconditionally: include <Availability.h> (include-guarded) first, then empty it.
    cat >$out/ios-compat.h <<EOF
    #include <Availability.h>
    #undef __IOS_PROHIBITED
    #define __IOS_PROHIBITED
    EOF
  '';
in
portableStdenv.mkDerivation (finalAttrs: {
  pname = "gdb";
  inherit version src;

  patches = [
    ./patches/gdb-fix-cross-python.patch
    ./patches/enable-silent.patch
    ./patches/darwin-target-match.patch
    ./patches/enable-debuginfod.patch
    # Android's MiniDebugInfo (.gnu_debugdata): symbols matched to pc, no warning per section
    ./patches/minidebuginfo-android.patch
  ]
  # Native aarch64-darwin support (Can Acar's "[PATCH 00/15] GDB: Initial AArch64-Darwin support",
  # https://inbox.sourceware.org/gdb-patches/20251029200227.91464-1-canacar@imcan.dev/), rebased
  # onto gdb 18.1: 02/15 is already upstream, 08/15 and 12/15 needed context fixes.
  ++ lib.optionals (stdenv.hostPlatform.isDarwin && stdenv.hostPlatform.isAarch64) (
    lib.sort (a: b: a < b) (lib.filesystem.listFilesRecursive ./patches/aarch64-darwin)
  )
  ++ lib.optionals isiOS (lib.sort (a: b: a < b) (lib.filesystem.listFilesRecursive ../ios/patches))
  ++ lib.optionals isAndroid (
    lib.sort (a: b: a < b) (lib.filesystem.listFilesRecursive ../android/patches)
  );

  postPatch = lib.optionalString stdenv.targetPlatform.isDarwin ''
    substituteInPlace gdb/darwin-nat.c \
      --replace-fail '#include "bfd/mach-o.h"' '#include "mach-o.h"'
  '';

  strictDeps = true;

  # For a native macOS build, nixpkgs' clang (unprefixed cc/c++/ld, like zig's) would come first
  # in PATH and build gdb instead of zig; build == host there, so zig serves as CC_FOR_BUILD too.
  depsBuildBuild = lib.optionals (
    !(stdenv.hostPlatform.isDarwin && stdenv.buildPlatform == stdenv.hostPlatform)
  ) [ buildPackages.stdenv.cc ];

  nativeBuildInputs = [
    pkg-config
    texinfo
  ]
  # nixpkgs' bintools for iOS (cctools) / Android / macOS from another OS don't work there; zig's
  # come with the stdenv
  ++ lib.optionals (!isiOS && !isAndroid && !crossDarwin) [ bintools ]
  ++ [

    # Needed when installing from git sources
    bison
    flex
    perl
  ]
  ++ lib.optionals stdenv.targetPlatform.isDarwin [
  ];

  # Left out on iOS: libipt (Intel PT); source-highlight (needs boost); libdebuginfod-zig (Zig
  # 0.17's std doesn't compile for iOS).
  buildInputs = [
    gmp-static
    mpfr-static
  ]
  ++ lib.optionals (!isiOS) [
    libipt-static
    sourceHighlight-static
  ]
  ++ [
    ncurses-static
    expat-static
    zlib-static
  ]
  ++ [
    zstd-static
    xz-static
  ]
  # debuginfod-zig maps nixpkgs platforms to zig targets itself, without Android
  ++ lib.optionals (!isiOS && !isAndroid) [ libdebuginfod-zig-static ]
  ++ lib.optionals withPython [ python3 ];

  passthru = {
    pythonVersion = if withPython then python3.pythonVersion else null;
    python = python3;
    pypiVersion = pypiVersion;
  };

  env = {
    NIX_CFLAGS_COMPILE = builtins.concatStringsSep " " (
      [
        "-Wno-format-nonliteral"
        "-fPIC"
      ]
      ++ lib.optionals stdenv.targetPlatform.isLinux [
        "-Wl,--build-id=sha1"
      ]
      ++ lib.optionals stdenv.targetPlatform.isDarwin [
      ]
      ++ lib.optionals isiOS [
        "-I${iosShim}"
        "-idirafter ${macos-sdk-headers}/usr/include"
      ]
      ++ lib.optionals isAndroid [
        # With _FORTIFY_SOURCE, Bionic declares open() & co. as overloads, so
        # gdb::handle_eintr (-1, ::open, ...) can't deduce the function type. Defined as 0, not
        # undefined: gdbsupport/common-defs.h defines it as 2 otherwise.
        "-D_FORTIFY_SOURCE=0"
        # gdbserver's configure assumes *-android* has no Elf{32,64}_auxv_t (true for NDKs < 9)
        # and skips the check, so linux-low.cc would redefine them.
        "-DHAVE_ELF32_AUXV_T=1"
        "-DHAVE_ELF64_AUXV_T=1"
      ]
    );

    CPPFLAGS = builtins.concatStringsSep " " ([
      "-I${libiconv-static}/include"
    ]);

    LDFLAGS = builtins.concatStringsSep " " (
      [
        "-L${libiconv-static}/lib"
      ]
      # a Python shipped next to gdb (iOS/Android) can need an rpath
      ++ (python3.gdbLdflags or [ ])
    );
  }
  // lib.optionalAttrs isiOS {
    # Before the build's own flags (NIX_CFLAGS_COMPILE goes after them), i.e. before gdb's
    # -include of common-defs.h, which pulls in stdlib.h.
    NIX_CFLAGS_COMPILE_BEFORE = "-include ${iosShim}/ios-compat.h";
  }
  // lib.optionalAttrs withPython {
    # since py3.14 probably this is required for cross compilation
    _PYTHON_PROJECT_BASE = "${python3}";
  };

  preConfigure = ''
    mkdir _build
    cd _build
  ''
  # gdb/configure looks for an unprefixed `pkg-config` (source-highlight, guile); cross-compiling,
  # nixpkgs' wrapper is only there as <host>-pkg-config ($PKG_CONFIG)
  + lib.optionalString (stdenv.buildPlatform != stdenv.hostPlatform) ''
    export pkg_config_prog_path=$(type -P "$PKG_CONFIG")
  '';
  configureScript = "../configure";

  configureFlags = [
    "--program-prefix="
    "--disable-werror"
    "--with-bugurl=https://github.com/pwndbg/pwndbg/issues"

    # Disable binutils
    "--disable-binutils"
    "--disable-ld"
    "--disable-gas"
    "--disable-gprofng"
    "--disable-gprof"
    "--disable-nls"

    "--enable-targets=all"
    "--enable-64-bit-bfd"
    "--disable-install-libbfd"
    "--disable-shared"
    "--enable-static"
    "--with-system-zlib"
    "--without-system-readline"

    "--with-system-gdbinit=/etc/gdb/gdbinit"
    "--with-system-gdbinit-dir=/etc/gdb/gdbinit.d"
    "--with-separate-debug-dir=/usr/lib/debug"
    "--with-jit-reader-dir=/usr/lib/gdb"
    "--with-auto-load-safe-path=${builtins.concatStringsSep ":" safePaths}"

    "--with-gmp=${gmp-static.dev}"
    "--with-mpfr=${mpfr-static.dev}"
    "--with-expat"
    "--with-libexpat-prefix=${expat-static.dev}"

    "--disable-sim"
    "--disable-inprocess-agent"
    (
      if withPython then
        "--with-python=${python3.pythonOnBuildForHost.interpreter}"
      else
        "--without-python"
    )
  ]
  ++ (
    if isiOS then
      [
        "--with-debuginfod=no"
        "--disable-source-highlight"
        "--without-libipt"
        "--build=${stdenv.buildPlatform.config}"
        "--host=${iosHost}"
        "--target=${iosHost}"
      ]
    else if isAndroid then
      [ "--with-debuginfod=no" ]
    else
      [ "--with-debuginfod=yes" ]
  );

  configurePlatforms = lib.optionals (!isiOS) [
    "build"
    "host"
    "target"
  ];

  # TODO:
  # fix: --with-python=/nix/store/g61j9ws03l841jyb2wxin8ab0dqh5viv-python3-3.14.0a6
  # fix: --with-python-libdir=/nix/store/g61j9ws03l841jyb2wxin8ab0dqh5viv-python3-3.14.0a6/lib

  # TODO: to powinno byc lib/python3.12/site-packages/gdb/
  # TODO: __init__.py powinno zwraca komunikat jakis lepszy jak _gdb import sie wywali
  # fix: --with-gdb-datadir=/nix/store/cgal8dan40165178zjzgfyahzd5hm596-gdb-16.2/share/gdb

  # see -D_FORTIFY_SOURCE=0 above
  ${if isAndroid then "hardeningDisable" else null} = [
    "fortify"
    "fortify3"
  ];

  enableParallelBuilding = true;
  separateDebugInfo = !isiOS;

  dontStrip = true;
  doCheck = false;

  postInstall =
    lib.optionalString (stdenv.targetPlatform.isDarwin && !isiOS) ''
      find $out/bin/ -type f -exec dsymutil {} \;
    ''
    # iOS/Android: the Python runtime (libpython, standard library) goes next to gdb
    + (python3.installGdbRuntime or "");

  # Signed last (fixup could still modify it), with the debugger entitlements for jailbroken iOS;
  # on the device it may need re-signing: `ldid -Sgdb-ios.entitlements gdb`.
  ${if isiOS then "postFixup" else null} = ''
    ${lib.optionalString withPython ''
      # the bundled Python's libraries and extension modules (ad-hoc, no entitlements)
      find $out/Frameworks $out/lib -type f \( -name '*.so' -o -name '*.dylib' -o -path '*/Python.framework/Python' \) \
        -exec ${lib.getExe buildPackages.ldid} -S {} \;
    ''}
    ${lib.getExe buildPackages.ldid} -S${../ios/gdb-ios.entitlements} $out/bin/gdb
    cp ${../ios/gdb-ios.entitlements} $out/gdb-ios.entitlements
  '';

  # Android: libpython3.14.so is shipped in lib/ (after fixup, which would shrink the RUNPATH)
  ${if isAndroid && python3 ? gdbRunpath then "postFixup" else null} = ''
    ${lib.getExe buildPackages.patchelf} --set-rpath '${python3.gdbRunpath}' $out/bin/gdb
  '';

  #  postInstall = ''
  #    cd gdb
  #
  #    substituteInPlace ../../gdb/gdb.c \
  #      --replace-fail 'main (int argc, char **argv)' 'mainX (int argc, char **argv)'
  #
  #    substituteInPlace ../../gdb/maint.c \
  #      --replace-fail 'extern int main (int, char **);' '//extern int main (int, char **);'
  #
  #    substituteInPlace ../../gdb/maint.c \
  #      --replace-fail 'monstartup ((unsigned long) &main, (unsigned long) TEXTEND);' '//monstartup ((unsigned long) &main, (unsigned long) TEXTEND);'
  #
  #    make libgdb.a
  #    gcc -shared -o libgdb.so \
  #      -Wl,--whole-archive ./libgdb.a -Wl,--no-whole-archive \
  #      ../gdbsupport/libgdbsupport.a \
  #      ../libctf/.libs/libctf.a \
  #      ../bfd/.libs/libbfd.a \
  #      ../libiberty/pic/libiberty.a \
  #      ../readline/readline/libreadline.a \
  #      ../libdecnumber/libdecnumber.a \
  #      ../opcodes/.libs/libopcodes.a \
  #      ../gnulib/import/libgnu.a \
  #      ../readline/readline/libhistory.a \
  #      -ldebuginfod \
  #      -lpython3.10 \
  #      -lmpfr \
  #      -llzma \
  #      -lz \
  #      -lgmp \
  #      -lncurses \
  #      -ltinfo \
  #      -lexpat \
  #      -lzstd \
  #      -lsource-highlight \
  #      -lipt \
  #      ${libiconv-static}/lib/libiconv.a \
  #      ${libcxx}/lib/libc++.a ${libcxx}/lib/libc++abi.a \
  #      -lm \
  #      -Wl,--no-undefined
  #    mkdir -p $out/lib/
  #    cp libgdb.so $out/lib/
  #  '';
})
