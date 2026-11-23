# CPython for iOS (arm64) from BeeWare's Python-Apple-support (CPython's own iOS build,
# PEP 730), packaged for gdb.nix as its `python3`:
#   - include/python3.14, lib/libpython3.14.dylib (-> Frameworks/Python.framework): to build against
#   - bin/gdb-python-config: answers gdb's configure `python-config.py` queries, as this Python
#     can't run on the build machine
#   - passthru.installGdbRuntime: copies Python.framework and the standard library next to gdb.
#     gdb's --prefix is given as the Python exec prefix, so gdb finds its Python home relative to
#     its own location (lib/python3.14 next to bin/).
{
  lib,
  buildPackages,
  fetchurl,
}:
let
  version = "3.14";
  supportTag = "3.14-b14"; # CPython 3.14.10
  src = fetchurl {
    url = "https://github.com/beeware/Python-Apple-support/releases/download/${supportTag}/Python-${version}-iOS-support.${lib.removePrefix "${version}-" supportTag}.tar.gz";
    hash = "sha256-cD/4IlKfRu3LzYuICWslRPaZDzEJrTi0tLYbtImnwe4=";
  };

  self =
    buildPackages.runCommand "python${version}-ios-${supportTag}"
      {
        passthru = {
          pythonVersion = version;
          pythonOnBuildForHost.interpreter = "${self}/bin/gdb-python-config";
          installGdbRuntime = ''
            mkdir -p $out/Frameworks $out/lib
            cp -R ${self}/Frameworks/Python.framework $out/Frameworks/
            cp -R ${self}/lib/python${version} $out/lib/
            chmod -R u+w $out/Frameworks $out/lib/python${version}
          '';
          # gdb finds Python.framework through this rpath
          gdbLdflags = [ "-Wl,-rpath,@executable_path/../Frameworks" ];
        };
      }
      ''
        tar -xzf ${src} -C $TMPDIR
        xc=$TMPDIR/Python.xcframework
        p=$xc/ios-arm64

        mkdir -p $out/bin $out/include $out/lib $out/Frameworks
        cp -R $p/include/python${version} $out/include/
        cp -R $p/Python.framework $out/Frameworks/
        ln -s ../Frameworks/Python.framework/Python $out/lib/libpython${version}.dylib
        # pure-Python standard library, plus the arm64 extension modules and sysconfig data
        cp -R $xc/lib/python${version} $out/lib/
        cp -R $p/lib-arm64/python${version}/. $out/lib/python${version}/

        cat >$out/bin/gdb-python-config <<'EOF'
        #!${buildPackages.runtimeShell}
        # Called as `$0 .../python-config.py --option` by gdb's configure.
        case "$2" in
        --includes | --cflags) echo "-I@self@/include/python${version}" ;;
        --ldflags | --libs) echo "-L@self@/lib -lpython${version}" ;;
        # gdb's own prefix ($out of the gdb build): the Python home is shipped next to gdb
        --exec-prefix | --prefix) echo "''${out:?}" ;;
        *) exit 1 ;;
        esac
        EOF
        substituteInPlace $out/bin/gdb-python-config --replace-fail @self@ $out
        chmod +x $out/bin/gdb-python-config
      '';
in
self
