{
  lib,
  runCommand,
  zig,
  stdenv,
  makeWrapper,
  runtimeShell,
  # libc file for zig (ZIG_LIBC); set for targets zig ships no libc for (iOS)
  zigLibc ? "",
  # zig's -target (zig/default.nix), for the objects sectcreate.sh makes
  zigTarget ? "",
}:
let
  targetPrefix = lib.optionalString (
    stdenv.hostPlatform != stdenv.targetPlatform
  ) "${stdenv.targetPlatform.config}-";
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
      inherit targetPrefix;

      # Read by cc-wrapper (with the wrapper's targetPlatform) to drop hardening flags
      # zig's clang rejects for that target; same idea as nixpkgs' clang.
      hardeningUnsupportedFlagsByTargetPlatform =
        targetPlatform:
        lib.optional (!(targetPlatform.isx86_64 || targetPlatform.isAarch64)) "zerocallusedregs"
        ++ lib.optional (
          targetPlatform.isLoongArch64 || targetPlatform.isAarch32 || targetPlatform.isDarwin
        ) "stackclashprotection";
    };

    inherit zig;
  }
  (
    if zigLibc == "" then
      ''
        mkdir -p $out/bin
        for tool in cc c++ ld.lld; do
          makeWrapper "$zig/bin/zig" "$out/bin/$tool" \
            --add-flags "$tool" \
            --run "export ZIG_GLOBAL_CACHE_DIR=\$TMPDIR"
        done

        ln -s $out/bin/c++ $out/bin/clang++
        ln -s $out/bin/cc $out/bin/clang
        ln -s $out/bin/ld.lld $out/bin/ld
      ''
    else
      ''
        mkdir -p $out/bin
        # Drops:
        # - -bind_at_load: libtool adds it to C++ links on Darwin when MACOSX_DEPLOYMENT_TARGET
        #   is unset (assuming 10.0); zig's linker rejects it.
        # - -lc++/-lc++abi: libtool adds them to C++ links (from `$CXX -v`), and they'd resolve
        #   to the SDK's libc++ (.tbd, i.e. the system one), while the code is compiled against
        #   zig's libc++ headers; zig links its own libc++ statically anyway.
        # - -mmacos(x)-version-min=: see below.
        for tool in cc c++ ld.lld; do
          cat >"$out/bin/$tool" <<EOF
        #!${runtimeShell}
        export ZIG_GLOBAL_CACHE_DIR=\$TMPDIR ZIG_LIBC=${zigLibc}
        unset SDKROOT MACOSX_DEPLOYMENT_TARGET
        ${lib.optionalString stdenv.targetPlatform.isDarwin ''
          # zig's Mach-O linker has no -sectcreate: replaced by an object with that section
          . ${./sectcreate.sh}
          sectcreate_rewrite $zig/bin/zig ${zigTarget} "\$@" || exit 1
          set -- "\''${rewritten[@]}"
        ''}for arg; do
          shift
          case "\$arg" in
          -Wl,-bind_at_load | -bind_at_load | -lc++ | -lc++abi) ;;
          # the oldest supported OS version comes from zig's -target (CMake and nixpkgs' wrapper
          # add their own, newer one)
          -mmacosx-version-min=* | -mmacos-version-min=*) ;;
          # -l/-L as linker args (nixpkgs' wrapper passes NIX_LDFLAGS' -liconv & co. as -Wl,-l...):
          # ld64 takes them, zig's -Wl parser doesn't
          -Wl,-l* | -Wl,-L*)
            a=\''${arg#-Wl,}
            case "\$a" in
            -lc++ | -lc++abi) ;;
            *) set -- "\$@" "\$a" ;;
            esac
            ;;
          *) set -- "\$@" "\$arg" ;;
          esac
        done
        exec $zig/bin/zig $tool "\$@"
        EOF
          chmod +x "$out/bin/$tool"
        done

        ln -s $out/bin/c++ $out/bin/clang++
        ln -s $out/bin/cc $out/bin/clang
        ln -s $out/bin/ld.lld $out/bin/ld
      ''
  )
