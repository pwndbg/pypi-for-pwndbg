{
  gdb_drv,
  lib,
  runCommand,
  stdenv,
  nukeReferences,
  patchelf,
  python3,
  python3Packages,
  bintools,
  llvm,
  rcodesign,
  buildPackages,
}:
let
  # nuke-refs re-signs aarch64-darwin binaries with cctools' tools (Darwin-only); macOS binaries
  # are signed below with rcodesign anyway
  nukeRefs = buildPackages.nukeReferences.override { signingUtils = ""; };
  removeDot = str: builtins.replaceStrings [ "." ] [ "" ] str;
  targetPrefix = lib.optionalString (
    stdenv.buildPlatform != stdenv.targetPlatform
  ) "${stdenv.targetPlatform.config}-";
  system = stdenv.targetPlatform.system;
  inherit (stdenv.targetPlatform) isAndroid;
  isMusl = stdenv.targetPlatform.isMusl;
  verify = if isAndroid then ../verify-android.py else ./verify.py;
  verifySystem = if isAndroid then wheelType else system + lib.optionalString isMusl "-musl";
  # musl's loader is also its libc: /lib/ld-musl-<arch>.so.1
  muslLoaderArch =
    {
      "x86_64-linux" = "x86_64";
      "aarch64-linux" = "aarch64";
      "loongarch64-linux" = "loongarch64";
      "s390x-linux" = "s390x";
      "riscv64-linux" = "riscv64";
      "powerpc64le-linux" = "powerpc64le";
      "armv7l-linux" = "armhf";
      "i686-linux" = "i386";
    }
    .${system};
  glibcInterpreterPath =
    {
      "x86_64-linux" = "/lib64/ld-linux-x86-64.so.2";
      "aarch64-linux" = "/lib/ld-linux-aarch64.so.1";

      "loongarch64-linux" = "/lib64/ld-linux-loongarch-lp64d.so.1";
      "s390x-linux" = "/lib/ld64.so.1";
      "riscv64-linux" = "/lib/ld-linux-riscv64-lp64d.so.1";
      "powerpc64le-linux" = "/lib64/ld64.so.2";
      "armv7l-linux" = "/lib/ld-linux-armhf.so.3";
      "i686-linux" = "/lib/ld-linux.so.2";

      "x86_64-darwin" = "";
      "aarch64-darwin" = "";
    }
    .${system};
  interpreterPath = if isMusl then "/lib/ld-musl-${muslLoaderArch}.so.1" else glibcInterpreterPath;
  origin = if isAndroid then "\${ORIGIN}" else "$ORIGIN";
  glibcWheelType =
    {
      "x86_64-linux" = "manylinux_2_28_x86_64";
      "aarch64-linux" = "manylinux_2_28_aarch64";

      "loongarch64-linux" = "manylinux_2_36_loongarch64";
      "s390x-linux" = "manylinux_2_28_s390x";
      "riscv64-linux" = "manylinux_2_39_riscv64";
      "powerpc64le-linux" = "manylinux_2_32_ppc64le";
      "armv7l-linux" = "manylinux_2_31_armv7l";
      "i686-linux" = "manylinux_2_28_i686";

      "x86_64-darwin" = "macosx_11_0_x86_64"; # zig: macOS >= 11.0
      "aarch64-darwin" = "macosx_11_0_arm64";
    }
    .${system};
  # musl 1.2 (time64): zig's bundled musl
  wheelType =
    if isAndroid then
      "android_${stdenv.targetPlatform.androidSdkVersion}_arm64_v8a"
    else if isMusl then
      "musllinux_1_2_${lib.head (builtins.match "manylinux_[0-9]+_[0-9]+_(.*)" glibcWheelType)}"
    else
      glibcWheelType;

  final =
    runCommand "build-wheel"
      {
        nativeBuildInputs = [
          nukeRefs
          llvm
          python3
          python3Packages.setuptools
          python3Packages.wheel
        ]
        ++ lib.optionals stdenv.hostPlatform.isLinux [
          patchelf
        ]
        # llvm-install-name-tool/llvm-otool (from llvm) and rcodesign instead of cctools/sigtool,
        # which only run on macOS
        ++ lib.optionals stdenv.hostPlatform.isDarwin [
          rcodesign
        ];
        env.IS_LINUX = if stdenv.hostPlatform.isLinux then "1" else "0";
        env.IS_ANDROID = if isAndroid then "1" else "0";
        env.BUILD_DEBUG_TARBALL = "0";

        passthru = {
          debug = final.overrideAttrs (old: {
            env = old.env // {
              BUILD_DEBUG_TARBALL = "1";
            };
          });
        };
      }
      ''
        set -ex
        mkdir $out
        mkdir build

        cd build
        cp ${./setup.py} setup.py
        substituteInPlace setup.py \
          --replace-fail '@version@' "${gdb_drv.pypiVersion}"

        cp ${./MANIFEST.in} MANIFEST.in
        cp -rf ${./src} src
        chmod -R +w ./src/

        PY_VERSION="${removeDot gdb_drv.pythonVersion}"
        GDB_DIR="${gdb_drv}"
        export GDB_WHEEL_TAG=cp$PY_VERSION-cp$PY_VERSION-${wheelType}
        WHEEL_OUT_NAME=gdb_for_pwndbg-${gdb_drv.pypiVersion}-$GDB_WHEEL_TAG

        mkdir -p ./src/gdb_for_pwndbg/_vendor/bin
        mkdir -p ./src/gdb_for_pwndbg/_vendor/share

        cp $GDB_DIR/bin/gdb ./src/gdb_for_pwndbg/_vendor/bin/
        cp -rf $GDB_DIR/share/gdb/python/gdb/ ./src/

        mkdir -p ./src/gdb_for_pwndbg/_vendor/share/gdb/
        cp -rf $GDB_DIR/share/gdb/syscalls/ ./src/gdb_for_pwndbg/_vendor/share/gdb/
        chmod -R +w ./src/

        if [ "$IS_LINUX" -eq 1 ]; then
            cp $GDB_DIR/bin/gdbserver ./src/gdb_for_pwndbg/_vendor/bin/
            chmod -R +w ./src/

            # Android already uses the NDK's /system/bin/linker64.
            if [ "$IS_ANDROID" -eq 0 ]; then
                # On musl Zig links gdbserver fully statically (no interpreter).
                if patchelf --print-interpreter ./src/gdb_for_pwndbg/_vendor/bin/gdbserver >/dev/null 2>&1; then
                    patchelf --set-interpreter ${interpreterPath} ./src/gdb_for_pwndbg/_vendor/bin/gdbserver
                fi
                patchelf --set-interpreter ${interpreterPath} ./src/gdb_for_pwndbg/_vendor/bin/gdb
            fi

            # Keep any new LOAD segment aligned for 16 KiB Android devices.
            patchelf ${lib.optionalString isAndroid "--page-size 16384"} \
                --set-rpath '${origin}/../../../../../../lib' ./src/gdb_for_pwndbg/_vendor/bin/gdb
        else
            # whatever install name the build's libpython had (nixpkgs: store path, PBS: @rpath/...)
            OLD_LIBPYTHON=$(llvm-otool -L ./src/gdb_for_pwndbg/_vendor/bin/gdb | awk '/libpython/ { print $1; exit }')
            test -n "$OLD_LIBPYTHON"
            llvm-install-name-tool \
                -change \
                "$OLD_LIBPYTHON" \
                '@executable_path/../../../../../../lib/libpython${gdb_drv.pythonVersion}.dylib' \
                ./src/gdb_for_pwndbg/_vendor/bin/gdb

            cp -rf $GDB_DIR/bin/gdb.dSYM ./src/gdb_for_pwndbg/_vendor/gdb.dSYM
            chmod -R +w ./src/
        fi

        if [ "$BUILD_DEBUG_TARBALL" -eq 1 ]; then
          tar cvfJ $out/$WHEEL_OUT_NAME.debug.tar.xz \
            --owner=0 --group=0 --mode=u+rw,uga+r \
            --mtime='1970-01-01' \
            -C ./src \
            --transform="s|^./|./$WHEEL_OUT_NAME/|" \
            .
        fi
        find ./src/ -name "*.dSYM" -type d -prune -exec rm -rf {} +

        llvm-strip ./src/gdb_for_pwndbg/_vendor/bin/gdb
        nuke-refs ./src/gdb_for_pwndbg/_vendor/bin/gdb

        if [ "$IS_LINUX" -eq 1 ]; then
            llvm-strip ./src/gdb_for_pwndbg/_vendor/bin/gdbserver
            nuke-refs ./src/gdb_for_pwndbg/_vendor/bin/gdbserver
        else
            # llvm-install-name-tool/llvm-strip leave the string table 4-byte aligned (dyld
            # rejects that in dylibs, so far tolerates it in executables)
            python3 ${../macho-align-strtab.py} ./src/gdb_for_pwndbg/_vendor/bin/gdb

            # install_name_tool, llvm-strip and nuke-refs invalidate the signature.
            # Re-sign ad-hoc with the debugger entitlement, so that gdb can get the
            # task port of the inferior (task_for_pid) without root.
            rcodesign sign --entitlements-xml-file ${./gdb.entitlements} ./src/gdb_for_pwndbg/_vendor/bin/gdb
        fi

        python3 ${verify} ${verifySystem} ${gdb_drv.pythonVersion} ./src/gdb_for_pwndbg/_vendor/bin/gdb
        if [ "$IS_LINUX" -eq 1 ]; then
            python3 ${verify} ${verifySystem} ${gdb_drv.pythonVersion} ./src/gdb_for_pwndbg/_vendor/bin/gdbserver
        fi

        python3 setup.py bdist_wheel
        mv dist/$WHEEL_OUT_NAME.whl $out/
      '';
in
final
