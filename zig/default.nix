# Zig toolchain (cc/bintools wrappers + stdenv) around a prebuilt `zig` binary
# (from zig-overlay, see flake.nix). Called from `buildPackages`, so `stdenv.targetPlatform`
# is the platform the wrapped compiler emits code for.
{
  lib,
  stdenv,
  callPackage,
  wrapCCWith,
  wrapBintoolsWith,
  overrideCC,
  zig,
  apple-sdk ? null,
}:
let
  inherit (stdenv) targetPlatform;

  glibcVersion =
    if targetPlatform.isLoongArch64 then
      ".2.36"
    # zig >= 0.16 forces IEEE 128-bit `long double` on PowerPC (`-mabi=ieeelongdouble`), whose
    # `__*ieee128` functions (printf & co.) glibc only has since 2.32
    else if targetPlatform.isPower64 then
      ".2.32"
    else
      ".2.28";
  abiVersion =
    if targetPlatform.isGnu then
      glibcVersion
    else if targetPlatform.isMusl then
      ""
    else
      throw "not supported abi version ${targetPlatform.parsed.abi.name}";

  # Oldest macOS the binaries run on; matches the wheel tag (`macosx_11_0_*`, see wheel.nix).
  # zig's bundled macOS headers/libSystem stubs don't go below 11.0. The version in `-target`
  # wins over the cc-wrapper's `-mmacos-version-min=<darwinMinVersion>` (both for the
  # availability macros and LC_BUILD_VERSION), so no need to touch the platform.
  macosMinVersion = "11.0";

  target =
    if targetPlatform.isAndroid then
      "aarch64-linux-android.${targetPlatform.androidSdkVersion}"
    else if targetPlatform.isLinux && targetPlatform.is32bit then
      "${targetPlatform.parsed.cpu.family}-linux-${targetPlatform.parsed.abi.name}${abiVersion}"
    else if targetPlatform.isLinux then
      "${targetPlatform.parsed.cpu.name}-linux-${targetPlatform.parsed.abi.name}${abiVersion}"
    else if targetPlatform.isDarwin then
      "${targetPlatform.parsed.cpu.name}-macos.${macosMinVersion}"
    else
      throw "not supported target";

  # macOS: zig compiles and links by itself (own Mach-O linker, libSystem stubs, static libc++),
  # so no libc and no SDK in the wrappers (nixpkgs' would be apple-sdk/libSystem, which
  # propagate Darwin packages built with this very compiler), and the bintools are only for build
  # systems and setup hooks: llvm tools, which unlike cctools also run on Linux (cross builds);
  # zig's `ld.lld` is ELF-only.
  noNixLibc = lib.optionalAttrs (targetPlatform.isDarwin || targetPlatform.isAndroid) {
    libc = null;
    apple-sdk = null;
  };

  bintools = wrapBintoolsWith (
    {
      bintools =
        if targetPlatform.isDarwin then
          callPackage ./bintools-darwin.nix { }
        else
          callPackage ./bintools.nix { inherit zig; };
    }
    // noNixLibc
  );

  # The raw Apple SDK (fixed-output, platform independent; `apple-sdk` itself is Darwin-only and
  # propagates Darwin packages). zig ships no frameworks and lacks a few headers gdb needs
  # (mach/mach_vm.h, sys/ptrace.h, sys/syscall.h): frameworks via -F (gdb needs CoreFoundation,
  # pulled in by gnulib/gettext's locale code), headers via -idirafter, so zig's own headers and
  # the packages' -I paths win. CoreFoundation.tbd re-exports /usr/lib/libobjc.A.dylib, which zig
  # resolves through the library search path; expose only libobjc from the SDK's usr/lib, so that
  # -lz/-liconv/-lncurses/... can't pick the SDK's system dylibs.
  sdkroot =
    (apple-sdk.override {
      darwinSdkMajorVersion = lib.versions.major targetPlatform.darwinSdkVersion;
    }).src;
  darwinFlags = lib.optionalString targetPlatform.isDarwin ''
    mkdir -p $out/lib/apple-sdk
    ln -s ${sdkroot}/usr/lib/libobjc.tbd ${sdkroot}/usr/lib/libobjc.A.tbd $out/lib/apple-sdk/
    printf ' %s ' "-F${sdkroot}/System/Library/Frameworks" >> $out/nix-support/cc-cflags
    printf ' %s ' "-idirafter ${sdkroot}/usr/include" >> $out/nix-support/cc-cflags
    printf ' %s ' "-L$out/lib/apple-sdk" >> $out/nix-support/cc-ldflags
  '';

  cc = wrapCCWith (
    {
      cc = callPackage ./cc.nix {
        inherit zig;
        darwinSdkroot = if targetPlatform.isDarwin then sdkroot else null;
        androidLibc = if targetPlatform.isAndroid then callPackage ./android { } else null;
      };
      inherit bintools;
      extraPackages = [ ];
      nixSupport.cc-cflags = [
        "-target"
        target
      ]
      # Zig already requires PIE for Android executables. An explicit -pie
      # would also apply to shared libraries and conflict with -shared.
      ++ lib.optional targetPlatform.isAndroid "-dynamic";
      extraBuildCommands =
        lib.optionalString targetPlatform.isLoongArch64 ''
          substituteInPlace $out/nix-support/cc-cflags-before \
            --replace-quiet -mno-strict-align "" \
            --replace-quiet -mstrict-align ""
        ''
        + lib.optionalString targetPlatform.isAndroid ''
          # Zig derives __ANDROID_API__ from the versioned target.
          substituteInPlace $out/nix-support/cc-cflags \
            --replace-fail "-D__ANDROID_API__=${targetPlatform.androidSdkVersion}" ""
        ''
        + darwinFlags;
    }
    // noNixLibc
  );
in
{
  inherit zig bintools cc;
  stdenv = overrideCC stdenv cc;
}
