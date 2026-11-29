{
  lldb_drv,
  libpython_loader_lldb,
  libpython_stub,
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
  targetPrefix = lib.optionalString (
    stdenv.buildPlatform != stdenv.targetPlatform
  ) "${stdenv.targetPlatform.config}-";
  lldbMajorMinorVersionArr = lib.versions.splitVersion lldb_drv.version;
  lldbPatchSuffix =
    if (builtins.length lldbMajorMinorVersionArr) >= 4 then
      (builtins.elemAt lldbMajorMinorVersionArr 3)
    else
      "";
  lldbMajorMinorVersion = "${builtins.elemAt lldbMajorMinorVersionArr 0}.${builtins.elemAt lldbMajorMinorVersionArr 1}${lldbPatchSuffix}";

  removeDot = str: builtins.replaceStrings [ "." ] [ "" ] str;
  interpreterPath =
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
    .${stdenv.targetPlatform.system};
  wheelType =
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
    .${stdenv.targetPlatform.system};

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
          --replace-fail '@version@' "${lldb_drv.pypiVersion}"

        cp ${./MANIFEST.in} MANIFEST.in
        cp -rf ${./src} src
        chmod -R +w ./src/

        MIN_PY_VERSION="cp310"
        PY_VERSION="${removeDot lldb_drv.pythonVersion}"
        LLDB_DIR="${lldb_drv}"
        WHEEL_OUT_NAME=lldb_for_pwndbg-${lldb_drv.pypiVersion}-$MIN_PY_VERSION-abi3-${wheelType}

        mkdir -p ./src/lldb_for_pwndbg/_vendor/bin
        mkdir -p ./src/lldb_for_pwndbg/_vendor/lib

        cp $LLDB_DIR/bin/lldb ./src/lldb_for_pwndbg/_vendor/bin/

        cp -rf $LLDB_DIR/lib/python*/site-packages/lldb/ ./src/
        chmod -R +w ./src/

        if [ "$IS_LINUX" -eq 1 ]; then
            cp $LLDB_DIR/bin/lldb-server ./src/lldb_for_pwndbg/_vendor/bin/

            # Fix lib
            lldb_python_so=$(basename $(ls ./src/lldb/native/_lldb*.so))
            rm ./src/lldb/native/$lldb_python_so
            cp $LLDB_DIR/lib/liblldb.so ./src/lldb/native/$lldb_python_so
            chmod -R +w ./src/

            patchelf --set-interpreter ${interpreterPath} ./src/lldb_for_pwndbg/_vendor/bin/lldb
            patchelf --set-interpreter ${interpreterPath} ./src/lldb_for_pwndbg/_vendor/bin/lldb-server
            patchelf --remove-rpath ./src/lldb_for_pwndbg/_vendor/bin/lldb-server

            # Bundle libpython_loader shim and use it instead of a specific libpython.
            # The shim reads PYTHONLOADER_LIBPYTHON (set by the Python wrapper) and dlopen's
            # the real libpython with RTLD_GLOBAL before any Python C API is called.
            mkdir -p ./src/lldb_for_pwndbg/_vendor/lib
            cp ${libpython_loader_lldb}/lib/libpython_loader_lldb.so ./src/lldb_for_pwndbg/_vendor/lib/
            cp ${lldb_drv.liblldb_stub}/lib/liblldb_stub.so ./src/lldb_for_pwndbg/_vendor/lib/

            patchelf --set-rpath '$ORIGIN/../lib' \
                     --add-needed libpython_loader_lldb.so \
                     --replace-needed liblldb.so.${lldbMajorMinorVersion} liblldb_stub.so \
                        ./src/lldb_for_pwndbg/_vendor/bin/lldb

            # cleanup
            libpython_name=$(patchelf --print-needed ./src/lldb/native/$lldb_python_so | grep libpython)
            patchelf --remove-needed $libpython_name --remove-rpath ./src/lldb/native/$lldb_python_so
        else
            # Fix lib
            lldb_python_so=$(basename $(ls ./src/lldb/native/_lldb*.so))
            rm ./src/lldb/native/$lldb_python_so
            cp $LLDB_DIR/lib/liblldb.dylib ./src/lldb/native/$lldb_python_so

            ls -al ./src/
            chmod -R +w ./src/

            cp ${libpython_stub}/lib/libpython_stub.dylib ./src/lldb/native/
            # whatever install name the build's libpython had (nixpkgs: store path, PBS: @rpath/...)
            org_libpython=$(llvm-otool -L ./src/lldb/native/$lldb_python_so | awk '/libpython/ { print $1; exit }')
            test -n "$org_libpython"
            llvm-install-name-tool \
                -change \
                "$org_libpython" \
                '@loader_path/libpython_stub.dylib' \
                ./src/lldb/native/$lldb_python_so

            llvm-install-name-tool \
                -id $lldb_python_so \
                ./src/lldb/native/$lldb_python_so

            mkdir -p ./src/lldb_for_pwndbg/_vendor/lib
            cp ${libpython_loader_lldb}/lib/libpython_loader_lldb.dylib ./src/lldb_for_pwndbg/_vendor/lib/

            # liblldb's install_name carries the SOVERSION (major.minor), not the
            # full version, so match what the binary actually references -- same
            # name the Linux --replace-needed above uses.
            llvm-install-name-tool \
                -change \
                '@rpath/liblldb.${lldbMajorMinorVersion}.dylib' \
                "@executable_path/../lib/libpython_loader_lldb.dylib" \
                ./src/lldb_for_pwndbg/_vendor/bin/lldb

            # extra patch libcurl.4.dylib
            org_libcurl_path=$(llvm-otool -L ./src/lldb/native/$lldb_python_so | grep libcurl.4.dylib | awk '{print $1}')
            cp $org_libcurl_path ./src/lldb/native/libcurl.4.dylib

            llvm-install-name-tool \
                -id "libcurl.4.dylib" \
                ./src/lldb/native/libcurl.4.dylib

            llvm-install-name-tool \
                -change \
                $org_libcurl_path \
                "@loader_path/libcurl.4.dylib" \
                ./src/lldb/native/$lldb_python_so

            llvm-strip -S ./src/lldb/native/libcurl.4.dylib
            nuke-refs ./src/lldb/native/libcurl.4.dylib

            # macOS: `process launch` expands the arguments through lldb-argdumper, looked up
            # next to liblldb (Linux: lldb-server does that itself)
            cp $LLDB_DIR/bin/lldb-argdumper ./src/lldb/native/
            chmod +w ./src/lldb/native/lldb-argdumper

            # debug symbols
            cp -rf $LLDB_DIR/lib/liblldb*.dSYM ./src/lldb/native/$lldb_python_so.dSYM
            cp -rf $LLDB_DIR/bin/lldb.dSYM ./src/lldb_for_pwndbg/_vendor/lldb.dSYM
            chmod -R +w ./src/
        fi

        # symlink into the build tree (macOS gets a copy in native/ above)
        rm ./src/lldb/lldb-argdumper

        if [ "$BUILD_DEBUG_TARBALL" -eq 1 ]; then
          tar cvfJ $out/$WHEEL_OUT_NAME.debug.tar.xz \
            --owner=0 --group=0 --mode=u+rw,uga+r \
            --mtime='1970-01-01' \
            -C ./src \
            --transform="s|^./|./$WHEEL_OUT_NAME/|" \
            .
        fi
        find ./src/ -name "*.dSYM" -type d -prune -exec rm -rf {} +

        llvm-strip ./src/lldb_for_pwndbg/_vendor/bin/lldb
        nuke-refs ./src/lldb_for_pwndbg/_vendor/bin/lldb

        if [ "$IS_LINUX" -eq 1 ]; then
            llvm-strip ./src/lldb_for_pwndbg/_vendor/bin/lldb-server
            nuke-refs ./src/lldb_for_pwndbg/_vendor/bin/lldb-server
        fi

        llvm-strip -S ./src/lldb/native/$lldb_python_so
        nuke-refs ./src/lldb/native/$lldb_python_so

        if [ "$IS_LINUX" -eq 1 ]; then
            llvm-strip -S ./src/lldb_for_pwndbg/_vendor/lib/libpython_loader_lldb.so
            nuke-refs ./src/lldb_for_pwndbg/_vendor/lib/libpython_loader_lldb.so

            llvm-strip -S ./src/lldb_for_pwndbg/_vendor/lib/liblldb_stub.so
            nuke-refs ./src/lldb_for_pwndbg/_vendor/lib/liblldb_stub.so
        else
            llvm-strip -S ./src/lldb_for_pwndbg/_vendor/lib/libpython_loader_lldb.dylib
            nuke-refs ./src/lldb_for_pwndbg/_vendor/lib/libpython_loader_lldb.dylib

            llvm-strip -S ./src/lldb/native/libpython_stub.dylib
            nuke-refs ./src/lldb/native/libpython_stub.dylib

            llvm-strip ./src/lldb/native/lldb-argdumper
            nuke-refs ./src/lldb/native/lldb-argdumper

            # llvm-install-name-tool/llvm-strip leave the string tables 4-byte aligned, which dyld
            # rejects in dylibs; they (and nuke-refs) also invalidate the signatures, and arm64
            # macOS refuses to load unsigned code: realign, then re-sign everything ad-hoc
            python3 ${../macho-align-strtab.py} \
                ./src/lldb_for_pwndbg/_vendor/bin/lldb \
                ./src/lldb_for_pwndbg/_vendor/lib/libpython_loader_lldb.dylib \
                ./src/lldb/native/$lldb_python_so \
                ./src/lldb/native/libpython_stub.dylib \
                ./src/lldb/native/libcurl.4.dylib \
                ./src/lldb/native/lldb-argdumper
            for f in ./src/lldb_for_pwndbg/_vendor/bin/lldb \
                     ./src/lldb_for_pwndbg/_vendor/lib/libpython_loader_lldb.dylib \
                     ./src/lldb/native/$lldb_python_so \
                     ./src/lldb/native/libpython_stub.dylib \
                     ./src/lldb/native/libcurl.4.dylib \
                     ./src/lldb/native/lldb-argdumper; do
                rcodesign sign "$f"
            done
        fi

        python3 ${./verify.py} ${stdenv.targetPlatform.system} ./src/lldb_for_pwndbg/_vendor/bin/lldb
        if [ "$IS_LINUX" -eq 1 ]; then
            python3 ${./verify.py} ${stdenv.targetPlatform.system} ./src/lldb_for_pwndbg/_vendor/bin/lldb-server
        fi
        python3 ${./verify.py} ${stdenv.targetPlatform.system} ./src/lldb/native/$lldb_python_so
        if [ "$IS_LINUX" -eq 0 ]; then
            python3 ${./verify.py} ${stdenv.targetPlatform.system} ./src/lldb/native/lldb-argdumper
        fi

        python3 setup.py bdist_wheel --py-limited-api $MIN_PY_VERSION
        mv dist/*.whl $out/$WHEEL_OUT_NAME.whl
      '';
in
final
