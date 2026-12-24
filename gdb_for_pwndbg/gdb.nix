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

  breakpointHook,
  python3,
  libcxx,
  libdebuginfod-zig-static,

  safePaths ? [
    # $debugdir:$datadir/auto-load are whitelisted by default by GDB
    "$debugdir"
    "$datadir/auto-load"
  ],
}:
let
  inherit (stdenv.hostPlatform) isAndroid;
in
portableStdenv.mkDerivation (finalAttrs: {
  pname = "gdb";
  inherit version src;

  patches = [
    ./patches/gdb-fix-cross-python.patch
    ./patches/enable-silent.patch
    ./patches/darwin-target-match.patch
    ./patches/enable-debuginfod.patch
    # Android's MiniDebugInfo (.gnu_debugdata): entry point 0 and only some sections
    ./patches/minidebuginfo-android.patch
  ]
  ++ lib.optional isAndroid ./patches/android.patch
  # Native aarch64-darwin support (Can Acar's "[PATCH 00/15] GDB: Initial AArch64-Darwin support",
  # https://inbox.sourceware.org/gdb-patches/20251029200227.91464-1-canacar@imcan.dev/), rebased
  # onto gdb 18.1: 02/15 is already upstream, 08/15 and 12/15 needed context fixes.
  ++ lib.optionals (stdenv.hostPlatform.isDarwin && stdenv.hostPlatform.isAarch64) (
    lib.sort (a: b: a < b) (lib.filesystem.listFilesRecursive ./patches/aarch64-darwin)
  );

  postPatch = lib.optionalString stdenv.targetPlatform.isDarwin ''
    substituteInPlace gdb/darwin-nat.c \
      --replace-fail '#include "bfd/mach-o.h"' '#include "mach-o.h"'

    # Decoding Intel PT from remote targets needs libipt, but only local recording needs Linux perf.
    substituteInPlace gdb/configure gdbserver/configure gdbsupport/configure \
      --replace-fail 'as_fn_error $? "linux/perf_event.h missing or too old" "$LINENO" 5' ':'
  '';

  strictDeps = true;

  depsBuildBuild = [ buildPackages.stdenv.cc ];

  nativeBuildInputs = [
    pkg-config
    texinfo

    # Needed when installing from git sources
    bison
    flex
    perl
  ]
  ++ lib.optionals stdenv.targetPlatform.isDarwin [
  ];

  buildInputs = [
    # its setup hook adds `-I` + `-liconv` (see flake.nix)
    libiconv-static
    gmp-static
    mpfr-static
    libipt-static
    ncurses-static
    expat-static
    zlib-static
    zstd-static
    xz-static
  ]
  ++ lib.optional (!isAndroid) libdebuginfod-zig-static
  ++ [ python3 ];

  passthru = {
    pythonVersion = python3.pythonVersion;
    python = python3;
    pypiVersion = pypiVersion;
  };

  # since py3.14 probably this is required for cross compilation
  env._PYTHON_PROJECT_BASE = "${python3}";
  # Keep $out/lib out of Android binaries. The wheel sets GDB's relative RUNPATH.
  env.NIX_NO_SELF_RPATH = lib.optionalString isAndroid "1";

  env.NIX_CFLAGS_COMPILE = builtins.concatStringsSep " " (
    [
      "-Wno-format-nonliteral"
      "-fPIC"
    ]
    ++ lib.optionals (stdenv.targetPlatform.isLinux && !isAndroid) [
      "-Wl,--build-id=sha1"
    ]
    ++ lib.optionals stdenv.targetPlatform.isDarwin [
      # zig's libc headers come from the newest macOS SDK, while we target macOS 11.0: clang
      # weak-imports anything newer, and calling it on an older macOS jumps to NULL. Make any
      # use of such an API without an availability check a build error instead.
      "-Werror=unguarded-availability"
    ]
  );

  preConfigure = ''
    # Guile is probed with `AC_PATH_PROG(..., pkg-config)`, which misses the
    # target-prefixed pkg-config of cross builds
    export ac_cv_path_pkg_config_prog_path=$(command -v "$PKG_CONFIG")
  ''
  + lib.optionalString isAndroid ''
    # Allow 16 KiB pages on newer Android devices.
    export LDFLAGS="$LDFLAGS -Wl,--build-id=sha1 -Wl,-z,max-page-size=16384"
    # Bionic declares variadic ptrace(int, ...). Skip the hundreds of fixed-arity probes.
    export gdb_cv_func_ptrace_args=int,int,long,long
    # gnulib can't run its probes when cross compiling for Bionic.
    export gl_cv_func_gettimeofday_clobber=no gl_cv_func_gettimeofday_posix_signature=yes
    export gl_cv_func_realpath_works=yes gl_cv_func_lstat_dereferences_slashed_symlink=yes
    export gl_cv_func_memchr_works=yes gl_cv_func_stat_file_slash=yes
    export gl_cv_func_strerror_0_works=yes gl_cv_func_working_strerror=yes
    export gl_cv_func_getcwd_path_max=yes
  ''
  + lib.optionalString stdenv.targetPlatform.isDarwin ''
    # AC_CHECK_FUNCS only links a dummy call, which succeeds against zig's (newest SDK)
    # libSystem.tbd. These are newer than macOS 11.0 (pipe2: macOS 27, strchrnul: macOS 15.4),
    # so gdb segfaulted at startup on older macOS (gdb_pipe_cloexec called pipe2 == NULL).
    # pipe2: use the pipe + FD_CLOEXEC fallback.
    export ac_cv_func_pipe2=no
    # strchrnul: gdb calls it directly and only gnulib's *replacement* mode hides the SDK
    # declaration (`#define strchrnul rpl_strchrnul`); with HAVE_STRCHRNUL=0 the call would
    # still go to the (unguarded, -Werror) system declaration.
    export ac_cv_func_strchrnul=yes
    export gl_cv_func_strchrnul_works=no
  ''
  + ''
    mkdir _build
    cd _build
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
    # Use GDB's Python styling support without GNU Source-highlight's external data files.
    "--disable-source-highlight"
    "--disable-sim"
    "--disable-inprocess-agent"
    # Prebuilt CPython: a script standing in for python-config, see python_pbs/
    "--with-python=${python3.gdbPythonConfig or python3.pythonOnBuildForHost.interpreter}"
    (if isAndroid then "--without-debuginfod" else "--with-debuginfod=yes")
    "--with-intel-pt=yes"
    "--with-lzma"
  ];

  configurePlatforms = [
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

  enableParallelBuilding = true;
  separateDebugInfo = true;

  dontStrip = true;
  doCheck = false;

  postInstall = lib.optionalString stdenv.targetPlatform.isDarwin ''
    find $out/bin/ -type f -exec ${stdenv.cc.targetPrefix}dsymutil {} \;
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
  #      -lipt \
  #      ${libiconv-static}/lib/libiconv.a \
  #      ${libcxx}/lib/libc++.a ${libcxx}/lib/libc++abi.a \
  #      -lm \
  #      -Wl,--no-undefined
  #    mkdir -p $out/lib/
  #    cp libgdb.so $out/lib/
  #  '';
})
