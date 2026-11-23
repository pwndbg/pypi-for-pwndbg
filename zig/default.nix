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
  writeText,
  buildPackages,
  zig,
  # macOS SDK (nixpkgs' apple-sdk source, see flake.nix `macos-sdk-headers`), zig's libc for macOS
  macosSdk ? null,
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
    else if targetPlatform.isAndroid then
      ".${targetPlatform.androidSdkVersion}"
    else
      throw "not supported abi version ${targetPlatform.parsed.abi.name}";

  # iOS: zig ships no libc for it, so the iPhoneOS SDK (ios/sdk.nix) is given as its libc
  # through a libc file (ZIG_LIBC). Zig only looks for -l libraries and frameworks in -L/-F
  # paths, not in that SDK, hence those flags.
  iosSdk = callPackage ../ios/sdk.nix { };
  appleSdk = if targetPlatform.isiOS then iosSdk else macosSdk;
  # The oldest macOS the binaries run on (LC_BUILD_VERSION minos); matches the wheel tags in
  # gdb_for_pwndbg/wheel.nix. nixpkgs' own darwinMinVersion (14.0 on aarch64) is newer.
  macosMinVersion = if targetPlatform.isAarch64 then "11.0" else "10.13";
  # Android: same, with the NDK's sysroot (Bionic). Zig links Android executables statically by
  # default, hence -dynamic (a regular PIE using /system/bin/linker64 and the system libc).
  ndkSysroot = callPackage ../android/ndk-sysroot.nix { };
  ndkLibDir = "${ndkSysroot}/usr/lib/${ndkSysroot.triple}/${targetPlatform.androidSdkVersion}";
  zigLibc =
    if targetPlatform.isDarwin then
      writeText "zig-libc-${targetPlatform.darwinPlatform}.txt" ''
        include_dir=${appleSdk}/usr/include
        sys_include_dir=${appleSdk}/usr/include
        cc_dir=
        crt_dir=${appleSdk}/usr/lib
        msvc_lib_dir=
        kernel32_lib_dir=
        darwin_sdk_dir=${appleSdk}
      ''
    else if targetPlatform.isAndroid then
      writeText "zig-libc-android.txt" ''
        include_dir=${ndkSysroot}/usr/include
        sys_include_dir=${ndkSysroot}/usr/include/${ndkSysroot.triple}
        cc_dir=${ndkLibDir}
        crt_dir=${ndkLibDir}
        msvc_lib_dir=
        kernel32_lib_dir=
        darwin_sdk_dir=
      ''
    else
      "";
  # nixpkgs' default libc (apple-sdk, bionic) can't be built for these; zig provides it (zigLibc)
  zigProvidesLibc = targetPlatform.isDarwin || targetPlatform.isAndroid;

  target =
    if targetPlatform.isiOS then
      "${targetPlatform.parsed.cpu.name}-ios.${targetPlatform.darwinMinVersion}"
    else if targetPlatform.isLinux && targetPlatform.is32bit then
      "${targetPlatform.parsed.cpu.family}-linux-${targetPlatform.parsed.abi.name}${abiVersion}"
    else if targetPlatform.isLinux then
      "${targetPlatform.parsed.cpu.name}-linux-${targetPlatform.parsed.abi.name}${abiVersion}"
    else if targetPlatform.isDarwin then
      "${targetPlatform.parsed.cpu.name}-macos.${macosMinVersion}"
    else
      throw "not supported target";

  bintools = wrapBintoolsWith (
    {
      bintools = callPackage ./bintools.nix (
        { inherit zig; } // lib.optionalAttrs targetPlatform.isDarwin { machoTools = buildPackages.llvm; }
      );
    }
    # nixpkgs' default libc for darwin targets is its (macOS) apple-sdk, which it can't build for
    # iOS; zig provides the libc there (zigLibc).
    // lib.optionalAttrs zigProvidesLibc {
      libc = null;
      apple-sdk = null;
    }
  );

  cc = wrapCCWith {
    cc = callPackage ./cc.nix {
      inherit zig zigLibc;
      zigTarget = target;
    };
    inherit bintools;
    extraPackages = [ ];
    # see bintools above
    ${if zigProvidesLibc then "libc" else null} = null;
    ${if zigProvidesLibc then "apple-sdk" else null} = null;
    nixSupport = {
      cc-cflags = [
        "-target"
        target
      ]
      ++ lib.optionals targetPlatform.isDarwin [ "-F${appleSdk}/System/Library/Frameworks" ]
      ++ lib.optionals targetPlatform.isAndroid [ "-dynamic" ];
    }
    // lib.optionalAttrs targetPlatform.isDarwin {
      # The SDK's .tbd stubs go last among the -L paths (cc-ldflags ends up after NIX_LDFLAGS), so
      # static libraries from buildInputs (libexpat.a, ...) win over the system ones.
      cc-ldflags = [ "-L${appleSdk}/usr/lib" ];
    }
    # zig doesn't search crt_dir for -lc/-ldl/...
    // lib.optionalAttrs targetPlatform.isAndroid {
      cc-ldflags = [ "-L${ndkLibDir}" ];
    };
    extraBuildCommands =
      lib.optionalString targetPlatform.isLoongArch64 ''
        substituteInPlace $out/nix-support/cc-cflags-before \
          --replace-quiet -mno-strict-align "" \
          --replace-quiet -mstrict-align ""
      ''
      # zig's clang already defines __ANDROID_API__ (from the target's version); the wrapper's
      # -D__ANDROID_API__ redefines it, which fails every -Werror configure check
      + lib.optionalString targetPlatform.isAndroid ''
        substituteInPlace $out/nix-support/cc-cflags \
          --replace-fail -D__ANDROID_API__=${targetPlatform.androidSdkVersion} ""
      ''
      # The wrapper adds -mmacos-version-min=$MACOSX_DEPLOYMENT_TARGET (nixpkgs' darwinMinVersion)
      # before everything, overriding the version in zig's -target.
      + lib.optionalString (targetPlatform.isDarwin && !targetPlatform.isiOS) ''
        sed -i -E 's/-mmacos-version-min=[$][{][^}]*[}]/-mmacos-version-min=${macosMinVersion}/' \
          $out/nix-support/add-flags.sh
        grep -q -- '-mmacos-version-min=${macosMinVersion} ' $out/nix-support/add-flags.sh
      ''
      # nixpkgs' apple-sdk (replaced by zigLibc) exports SDKROOT for the build; tools such as CMake
      # (CMAKE_OSX_SYSROOT: find_library(CoreFoundation), ...) look for the SDK there. cc.nix unsets
      # it again for zig itself, which takes the SDK from ZIG_LIBC.
      + lib.optionalString targetPlatform.isDarwin ''
        echo 'export SDKROOT=${appleSdk}' >>$out/nix-support/setup-hook
      '';
  };
in
{
  inherit zig bintools cc;
  iosSdk = if targetPlatform.isiOS then iosSdk else null;
  ndkSysroot = if targetPlatform.isAndroid then ndkSysroot else null;
  stdenv = overrideCC stdenv cc;
}
