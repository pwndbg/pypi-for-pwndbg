# cctools replacement for macOS targets: nixpkgs' cctools (ld64, ar, install_name_tool, ...) only
# runs on Darwin, llvm's tools run anywhere. zig compiles and links by itself, so these are only
# needed by build systems and setup hooks (ar/ranlib for static libraries, strip,
# install_name_tool in fixDarwinDylibNames, dsymutil for gdb's .dSYM, ld for configure probes).
{
  lib,
  runCommand,
  stdenv,
  llvm,
  lld,
}:
let
  targetPrefix = lib.optionalString (
    stdenv.hostPlatform != stdenv.targetPlatform
  ) "${stdenv.targetPlatform.config}-";

  tools = {
    ar = "${llvm}/bin/llvm-ar";
    ranlib = "${llvm}/bin/llvm-ranlib";
    nm = "${llvm}/bin/llvm-nm";
    objcopy = "${llvm}/bin/llvm-objcopy";
    objdump = "${llvm}/bin/llvm-objdump";
    strip = "${llvm}/bin/llvm-strip";
    size = "${llvm}/bin/llvm-size";
    strings = "${llvm}/bin/llvm-strings";
    otool = "${llvm}/bin/llvm-otool";
    lipo = "${llvm}/bin/llvm-lipo";
    install_name_tool = "${llvm}/bin/llvm-install-name-tool";
    dsymutil = "${llvm}/bin/dsymutil";
    ld = "${lld}/bin/ld64.lld";
  };
in
runCommand "darwin-llvm-bintools-${llvm.version}"
  {
    passthru = {
      isLLVM = true;
      inherit targetPrefix;
    };
  }
  ''
    mkdir -p $out/bin
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (name: path: "ln -s ${path} $out/bin/${targetPrefix}${name}") tools
    )}
  ''
