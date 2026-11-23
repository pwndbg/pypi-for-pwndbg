# CPython for Android (aarch64) from python.org (CPython's own Android build, PEP 738; API 24+),
# packaged for gdb.nix as its `python3`:
#   - include/python3.14, lib/libpython3.14.so: to build against
#   - bin/gdb-python-config: answers gdb's configure `python-config.py` queries, as this Python
#     can't run on the build machine
#   - passthru.installGdbRuntime: copies libpython (+ its OpenSSL/SQLite) and the standard library
#     next to gdb. gdb's --prefix is given as the Python exec prefix, so gdb finds its Python home
#     relative to its own location (lib/python3.14 next to bin/).
{
  lib,
  buildPackages,
  fetchurl,
}:
let
  version = "3.14";
  fullVersion = "3.14.10";
  src = fetchurl {
    url = "https://www.python.org/ftp/python/${fullVersion}/python-${fullVersion}-aarch64-linux-android.tar.gz";
    hash = "sha256-QjyAuVczDPDruSubIPIpTCkhRKRBvbDOuMadFJKOVps=";
  };

  self =
    buildPackages.runCommand "python${fullVersion}-android-aarch64"
      {
        nativeBuildInputs = [ buildPackages.patchelf ];
        passthru = {
          pythonVersion = version;
          pythonOnBuildForHost.interpreter = "${self}/bin/gdb-python-config";
          installGdbRuntime = ''
            mkdir -p $out/lib
            cp -P ${self}/lib/*.so* $out/lib/
            cp -R ${self}/lib/python${version} $out/lib/
            chmod -R u+w $out/lib
          '';
          # libpython3.14.so is found through gdb's RUNPATH ($ORIGIN/../lib), set after the build
          gdbRunpath = "$ORIGIN/../lib";
        };
      }
      ''
        tar -xzf ${src} -C $TMPDIR
        p=$TMPDIR/prefix

        mkdir -p $out/bin $out/include $out/lib
        cp -R $p/include/python${version} $out/include/
        cp -P $p/lib/*.so* $out/lib/
        cp -R $p/lib/python${version} $out/lib/
        chmod -R u+w $out/lib

        # Extension modules need libpython/libssl_python/... from lib/; Bionic's linker doesn't
        # look next to the library that loads them, so give each its own RUNPATH.
        for f in $out/lib/*.so*; do
          [ -L "$f" ] || patchelf --set-rpath '$ORIGIN' "$f"
        done
        for f in $out/lib/python${version}/lib-dynload/*.so; do
          patchelf --set-rpath '$ORIGIN/../..' "$f"
        done

        cat >$out/bin/gdb-python-config <<'EOF'
        #!${buildPackages.runtimeShell}
        # Called as `$0 .../python-config.py --option` by gdb's configure.
        case "$2" in
        --includes | --cflags) echo "-I@self@/include/python${version}" ;;
        --ldflags | --libs) echo "-L@self@/lib -lpython${version} -ldl -llog -lm" ;;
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
