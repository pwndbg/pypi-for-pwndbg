{
  lib,
  stdenv,
  zig,
  runCommand,
  makeWrapper,
  # Mach-O aware nm/strip/... for iOS (zig has none; the host's GNU binutils can't read Mach-O).
  # Not named `llvm`, which callPackage would fill in.
  machoTools ? null,
}:
let
  targetPrefix = lib.optionalString (
    stdenv.hostPlatform != stdenv.targetPlatform
  ) "${stdenv.targetPlatform.config}-";
in
runCommand "zig-bintools-${zig.version}"
  {
    pname = "zig-bintools";
    inherit (zig) version meta;

    nativeBuildInputs = [ makeWrapper ];

    passthru = {
      isZig = true;
      inherit targetPrefix;
    };

    inherit zig;
  }
  (
    ''
      mkdir -p $out/bin
      for tool in ar objcopy ranlib ld.lld; do
        makeWrapper "$zig/bin/zig" "$out/bin/${targetPrefix}$tool" \
          --add-flags "$tool" \
          --run "export ZIG_GLOBAL_CACHE_DIR=\$TMPDIR"
      done

      ln -s $out/bin/${targetPrefix}ld.lld $out/bin/${targetPrefix}ld
    ''
    + lib.optionalString (machoTools != null) ''
      for tool in nm strip objdump size strings readelf otool lipo install-name-tool; do
        ln -s ${machoTools}/bin/llvm-$tool $out/bin/${targetPrefix}''${tool//-/_}
      done
      ln -s ${machoTools}/bin/dsymutil $out/bin/${targetPrefix}dsymutil
    ''
  )
