{
  lib,
  runCommand,
  zig,
  stdenv,
  makeWrapper,
  # macOS: the Apple SDK whose frameworks/headers the wrapper uses (zig/default.nix)
  darwinSdkroot ? null,
  androidLibc ? null,
}:
let
  targetPrefix = lib.optionalString (
    stdenv.hostPlatform != stdenv.targetPlatform
  ) "${stdenv.targetPlatform.config}-";
  androidSetup = ''
    export ZIG_LIBC=${androidLibc}/libc.txt
    # Zig defines this macro before nixpkgs supplies its own hardening mode.
    case " $* " in
      *" -D_LIBCPP_HARDENING_MODE="*) set -- -U_LIBCPP_HARDENING_MODE "$@" ;;
    esac
    # Zig forwards these queries verbatim to Clang, which spells android.30 as android30.
    case " $* " in
      *" -print-"*|*" --print-"*|*" -dump"*) set -- "''${@/#aarch64-linux-android./aarch64-linux-android}" ;;
    esac
  '';
in
runCommand "zig-cc-${zig.version}"
  {
    pname = "zig-cc";
    inherit (zig) version meta;

    nativeBuildInputs = [
      makeWrapper
    ];

    passthru = {
      isZig = true;
      inherit targetPrefix darwinSdkroot;

      # Read by cc-wrapper (with the wrapper's targetPlatform) to drop hardening flags
      # zig's clang rejects for that target; same idea as nixpkgs' clang.
      hardeningUnsupportedFlagsByTargetPlatform =
        targetPlatform:
        lib.optional (!(targetPlatform.isx86_64 || targetPlatform.isAarch64)) "zerocallusedregs"
        # macOS: clang only warns "argument unused" (breaks -Werror configure checks)
        ++ lib.optional (
          targetPlatform.isLoongArch64 || targetPlatform.isAarch32 || targetPlatform.isDarwin
        ) "stackclashprotection";
    };

    inherit zig;
  }
  ''
    mkdir -p $out/bin
    ${lib.optionalString (androidLibc != null) ''
      # Explicit -ldl/-lm use Zig's -L search path, separate from the CRT path in
      # libc.txt. Expose only Bionic here so -lz still picks our static library.
      libdir=$out/${stdenv.targetPlatform.config}/lib
      mkdir -p "$libdir"
      ln -s ${androidLibc}/lib/aarch64-linux-android/${stdenv.targetPlatform.androidSdkVersion}/lib{c,dl,m}.so "$libdir/"
    ''}
    for tool in cc c++ ld.lld; do
      makeWrapper "$zig/bin/zig" "$out/bin/$tool" \
        --add-flags "$tool" \
        ${lib.optionalString (androidLibc != null) "--run ${lib.escapeShellArg androidSetup}"} \
        --run "export ZIG_GLOBAL_CACHE_DIR=\$TMPDIR"
    done

    ln -s $out/bin/c++ $out/bin/clang++
    ln -s $out/bin/cc $out/bin/clang
    ln -s $out/bin/ld.lld $out/bin/ld
  ''
