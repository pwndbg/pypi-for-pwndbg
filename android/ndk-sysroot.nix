# Android NDK sysroot (Bionic headers, libc.so/libdl.so/... stubs, crt objects) for aarch64, so
# zig can build for Android (zig ships no Bionic). Only the sysroot is extracted from the
# official NDK zip; the NDK's compilers aren't used.
#
# A fixed-output fetch: works on any build platform, without accepting the SDK license through
# nixpkgs' androidenv.
{
  lib,
  fetchurl,
  unzip,
}:
let
  ndkVersion = "r26d"; # 26.3.11579264
in
fetchurl {
  pname = "android-ndk-sysroot-aarch64";
  version = ndkVersion;
  url = "https://dl.google.com/android/repository/android-ndk-${ndkVersion}-linux.zip";
  hash = "sha256-+wXiwYGL1hAU1LoRMj7yN6sFbVRPq8nCJnoR6iZokrA=";
  recursiveHash = true;
  downloadToTemp = true;

  nativeBuildInputs = [ unzip ];

  postFetch = ''
    sysroot=android-ndk-${ndkVersion}/toolchains/llvm/prebuilt/linux-x86_64/sysroot
    unzip -q "$downloadedFile" "$sysroot/*" -d "$TMPDIR/ndk"
    src=$TMPDIR/ndk/$sysroot

    mkdir -p $out/usr/include $out/usr/lib
    cp -r $src/usr/include/. $out/usr/include/
    # architecture-specific headers of the other targets aren't needed
    rm -rf $out/usr/include/{arm,i686,x86_64,riscv64}-linux-android*
    cp -r $src/usr/lib/aarch64-linux-android $out/usr/lib/
  '';

  passthru = {
    inherit ndkVersion;
    triple = "aarch64-linux-android";
  };
}
