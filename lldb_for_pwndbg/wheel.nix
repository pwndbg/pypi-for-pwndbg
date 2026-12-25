{
  lldb_drv,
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

  system = stdenv.targetPlatform.system;
  inherit (stdenv.targetPlatform) isAndroid isMusl;
  pythonTag = "cp${builtins.replaceStrings [ "." ] [ "" ] lldb_drv.pythonVersion}";
  abiTag = if isAndroid then "${pythonTag}-${pythonTag}" else "cp310-abi3";
  # verify.py's allowlist key
  verifySystem = system + lib.optionalString isMusl "-musl";
  verify =
    if isAndroid then
      "${../verify-android.py} ${wheelType} ${lldb_drv.pythonVersion} --lldb-version ${lldbMajorMinorVersion}"
    else
      "${./verify.py} ${verifySystem}";
  origin = if isAndroid then "\${ORIGIN}" else "$ORIGIN";
  # Keep new LOAD segments aligned on 16 KiB devices.
  patchElf = "patchelf" + lib.optionalString isAndroid " --page-size 16384";
  # musl's loader is also its libc: /lib/ld-musl-<arch>.so.1
  muslLoaderArch =
    {
      "x86_64-linux" = "x86_64";
      "aarch64-linux" = "aarch64";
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
          --replace-fail '@version@' "${lldb_drv.pypiVersion}"

        cp ${./MANIFEST.in} MANIFEST.in
        cp -rf ${./src} src
        chmod -R +w ./src/

        export LLDB_WHEEL_TAG="${abiTag}-${wheelType}"
        LLDB_DIR="${lldb_drv}"
        WHEEL_OUT_NAME=lldb_for_pwndbg-${lldb_drv.pypiVersion}-$LLDB_WHEEL_TAG

        mkdir -p ./src/lldb_for_pwndbg/_vendor/bin

        cp $LLDB_DIR/bin/lldb ./src/lldb_for_pwndbg/_vendor/bin/

        cp -rf $LLDB_DIR/lib/python*/site-packages/lldb/ ./src/
        chmod -R +w ./src/

        if [ "$IS_LINUX" -eq 1 ]; then
            # SBDebugger searches for lldb-server in ../bin relative to liblldb
            # when Python imports lldb without running the CLI or activating a venv.
            server=./src/lldb/bin/lldb-server
            mkdir -p ./src/lldb/bin
            cp $LLDB_DIR/bin/lldb-server "$server"

            # liblldb (no libpython dependency) and the Python script interpreter plugin side by
            # side: PluginManager loads liblldbPlugin* from liblldb's directory
            native=./src/lldb/native
            lldb_python_so=$(basename $(ls $native/_lldb*.so))
            rm $native/$lldb_python_so
            liblldb=liblldb.so.${lldbMajorMinorVersion}
            cp $LLDB_DIR/lib/$liblldb $native/
            cp $LLDB_DIR/lib/liblldbPluginScriptInterpreterPython.so $native/
            # the `_lldb` module: an empty library depending on the plugin (see lldb.nix)
            cp $LLDB_DIR/lib/lldb-python-module.so $native/$lldb_python_so
            chmod -R +w ./src/

            ${patchElf} --remove-rpath $native/$liblldb
            # Bionic needs a direct dependency to resolve the plugin's Py* symbols.
            # CPython or the LLDB launcher has already loaded this SONAME.
            ${patchElf} --set-rpath '${origin}' \
                ${lib.optionalString isAndroid "--add-needed libpython${lldb_drv.pythonVersion}.so"} \
                $native/liblldbPluginScriptInterpreterPython.so
            ${patchElf} --set-rpath '${origin}' \
                     --add-needed liblldbPluginScriptInterpreterPython.so \
                        $native/$lldb_python_so

            # Keep the NDK's /system/bin/linker64 on Android.
            if [ "$IS_ANDROID" -eq 0 ]; then
                patchelf --set-interpreter ${interpreterPath} ./src/lldb_for_pwndbg/_vendor/bin/lldb
            fi
            # lldb-server is fully static on musl.
            if patchelf --print-interpreter "$server" >/dev/null 2>&1; then
                if [ "$IS_ANDROID" -eq 0 ]; then
                    patchelf --set-interpreter ${interpreterPath} "$server"
                fi
                ${patchElf} --remove-rpath "$server"
            fi
            ${patchElf} --set-rpath '${origin}/../../../lldb/native' ./src/lldb_for_pwndbg/_vendor/bin/lldb
        else
            native=./src/lldb/native
            lldb_python_so=$(basename $(ls $native/_lldb*.so))
            rm $native/$lldb_python_so
            liblldb=liblldb.${lldbMajorMinorVersion}.dylib
            plugin=liblldbPluginScriptInterpreterPython.dylib
            cp $LLDB_DIR/lib/$liblldb $native/
            cp $LLDB_DIR/lib/$plugin $native/
            # the `_lldb` module: an empty library depending on the plugin (see lldb.nix)
            cp $LLDB_DIR/lib/lldb-python-module.dylib $native/$lldb_python_so
            chmod -R +w ./src/

            # point $1's dependency matching the awk regex $2 at $3
            relink() {
                local old
                old=$(llvm-otool -L "$1" | awk -v re="$2" 'NR > 1 && $1 ~ re { print $1; exit }')
                test -n "$old"
                llvm-install-name-tool -change "$old" "$3" "$1"
            }
            llvm-install-name-tool -id $liblldb $native/$liblldb
            llvm-install-name-tool -id $plugin $native/$plugin
            llvm-install-name-tool -id $lldb_python_so $native/$lldb_python_so
            relink $native/$plugin '/liblldb\\.[0-9]' @loader_path/$liblldb
            relink $native/$lldb_python_so '/liblldbPluginScriptInterpreterPython' @loader_path/$plugin
            relink ./src/lldb_for_pwndbg/_vendor/bin/lldb '/liblldb\\.[0-9]' \
                @executable_path/../../../lldb/native/$liblldb

            # libcurl (debuginfod) is a dylib on macOS
            org_libcurl_path=$(llvm-otool -L $native/$liblldb | awk '/libcurl\.4\.dylib/ { print $1; exit }')
            cp $org_libcurl_path $native/libcurl.4.dylib
            chmod +w $native/libcurl.4.dylib
            llvm-install-name-tool -id libcurl.4.dylib $native/libcurl.4.dylib
            llvm-install-name-tool -change $org_libcurl_path @loader_path/libcurl.4.dylib $native/$liblldb

            # macOS: `process launch` expands the arguments through lldb-argdumper, looked up
            # next to liblldb (Linux: lldb-server does that itself)
            cp $LLDB_DIR/bin/lldb-argdumper ./src/lldb/native/
            chmod +w ./src/lldb/native/lldb-argdumper

            # debug symbols
            # (dsymutil names them after the versioned files the symlinks point at)
            cp -rf $LLDB_DIR/lib/liblldb.*.dSYM $native/$liblldb.dSYM
            cp -rf $LLDB_DIR/lib/liblldbPluginScriptInterpreterPython*.dSYM $native/$plugin.dSYM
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
            llvm-strip "$server"
            nuke-refs "$server"
        fi

        llvm-strip -S ./src/lldb/native/$lldb_python_so
        nuke-refs ./src/lldb/native/$lldb_python_so

        if [ "$IS_LINUX" -eq 1 ]; then
            for f in $native/$liblldb $native/liblldbPluginScriptInterpreterPython.so; do
                llvm-strip -S $f
                nuke-refs $f
            done
        else
            for f in $native/$liblldb $native/$plugin $native/libcurl.4.dylib; do
                llvm-strip -S $f
                nuke-refs $f
            done

            llvm-strip ./src/lldb/native/lldb-argdumper
            nuke-refs ./src/lldb/native/lldb-argdumper

            # llvm-install-name-tool/llvm-strip leave the string tables 4-byte aligned, which dyld
            # rejects in dylibs; they (and nuke-refs) also invalidate the signatures, and arm64
            # macOS refuses to load unsigned code: realign, then re-sign everything ad-hoc
            macho_files="./src/lldb_for_pwndbg/_vendor/bin/lldb $native/$lldb_python_so
                $native/$liblldb $native/$plugin $native/libcurl.4.dylib $native/lldb-argdumper"
            python3 ${../macho-align-strtab.py} $macho_files
            for f in $macho_files; do
                rcodesign sign "$f"
            done
        fi

        python3 ${verify} ./src/lldb_for_pwndbg/_vendor/bin/lldb
        if [ "$IS_LINUX" -eq 1 ]; then
            python3 ${verify} "$server"
        fi
        python3 ${verify} ./src/lldb/native/$lldb_python_so
        if [ "$IS_LINUX" -eq 1 ]; then
            python3 ${verify} $native/$liblldb
            python3 ${verify} $native/liblldbPluginScriptInterpreterPython.so

            # the plugin is linked with -z undefs (for the Python C API): anything else left
            # undefined has to come from liblldb or libc (glibc: versioned symbols; musl: the
            # symbols zig's libc.so stub for it defines)
            missing=$(comm -23 \
                <(llvm-nm -D --undefined-only $native/liblldbPluginScriptInterpreterPython.so \
                    | awk '$1 == "U" && $2 !~ /@/ { print $2 }' | grep -vE '^_?Py' | sort -u) \
                <({
                    llvm-nm -D --defined-only $native/$liblldb | awk '{ print $3 }' | sed 's/@.*//'
                    ${lib.optionalString isMusl "sed -n 's/^\\([A-Za-z_][A-Za-z0-9_]*\\):$/\\1/p' ${lldb_drv.stdenv.cc.cc.zig}/lib/zig/libc/musl/libc.S"}
                } | sort -u))
            if [ -n "$missing" ]; then
                echo "liblldbPluginScriptInterpreterPython.so: unresolved symbols:" $missing
                exit 1
            fi

            # liblldb loads the plugin RTLD_GLOBAL: its static libedit/ncurses/libc++ must not
            # interpose e.g. Python's readline module (lldb-no-exclude-libs.patch)
            exported=$(llvm-nm -D --defined-only $native/liblldbPluginScriptInterpreterPython.so \
                | awk '{ print $3 }' | grep -vxE 'lldb_(initialize|terminate)_ScriptInterpreterPython|PyInit__lldb' || true)
            if [ -n "$exported" ]; then
                echo "liblldbPluginScriptInterpreterPython.so exports symbols:" $exported
                exit 1
            fi

            # lldb's copies of lldbHost/LLVMSupport/... must not interpose liblldb's
            # (lldb-no-exclude-libs.patch)
            exported=$(llvm-nm -D --defined-only ./src/lldb_for_pwndbg/_vendor/bin/lldb \
                | awk '$3 != "_IO_stdin_used" { print $3 }')
            if [ -n "$exported" ]; then
                echo "lldb exports symbols:" $exported
                exit 1
            fi
        else
            python3 ${verify} ./src/lldb/native/lldb-argdumper
            python3 ${verify} $native/$liblldb
            python3 ${verify} $native/$plugin

            # the plugin is linked with -undefined dynamic_lookup (for the Python C API)
            dynamic=$(llvm-nm -m --undefined-only $native/$plugin \
                | awk '/dynamically looked up/ && $NF !~ /^__?Py/ { print $NF }')
            if [ -n "$dynamic" ]; then
                echo "$plugin: unresolved symbols:" $dynamic
                exit 1
            fi
        fi

        python3 setup.py bdist_wheel
        mv dist/$WHEEL_OUT_NAME.whl $out/
      '';
in
final
