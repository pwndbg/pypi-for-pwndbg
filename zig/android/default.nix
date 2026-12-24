# Zig needs the NDK's Bionic headers, crt objects and API-specific stub libraries.
# Extract only the sysroot. No NDK executable needs to run on the build machine.
{
  stdenv,
  androidenv,
  runCommand,
  unzip,
}:
let
  api = stdenv.targetPlatform.androidSdkVersion;
  ndk =
    (androidenv.composeAndroidPackages {
      includeNDK = true;
      ndkVersion = "26.3.11579264";
    }).ndk-bundle;
  triple = "aarch64-linux-android";
in
assert stdenv.targetPlatform.isAarch64;
runCommand "android-${api}-libc" { nativeBuildInputs = [ unzip ]; } ''
  unzip -q ${builtins.head ndk.src} \
    '*/sysroot/usr/include/*' '*/sysroot/usr/lib/${triple}/${api}/*'
  mv */toolchains/llvm/prebuilt/*/sysroot/usr "$out"
  cat > "$out/libc.txt" <<EOF_LIBC
  include_dir=$out/include
  sys_include_dir=$out/include/${triple}
  crt_dir=$out/lib/${triple}/${api}
  cc_dir=$out/lib/${triple}/${api}
  msvc_lib_dir=
  kernel32_lib_dir=
  darwin_sdk_dir=
  EOF_LIBC
''
