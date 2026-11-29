# Prebuilt macOS CPython (python-build-standalone) to build gdb against: CPython's configure
# doesn't support cross builds for macOS (gdb for macOS is built on Linux too), and gdb only needs
# the headers and libpython to link against (at runtime libpython comes from the user's venv).
{
  lib,
  stdenvNoCC,
  fetchurl,
  buildPackages,

  pythonVersion,
  version,
  url,
  sha256,
}:
let
  python = stdenvNoCC.mkDerivation {
    pname = "python3-pbs";
    inherit version;

    src = fetchurl { inherit url sha256; };

    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;

    installPhase = ''
      runHook preInstall
      mkdir -p $out/lib
      cp -r include $out/include
      cp lib/libpython${pythonVersion}.dylib $out/lib/
      runHook postInstall
    '';

    passthru = {
      inherit pythonVersion;
      # for build tools: LLDB's cmake (FindPython3 next to these headers/libpython) and its
      # get-python-config.py (python3.X paths; with --stable-abi otherwise the same on Linux and
      # macOS), so the same version, running on the build machine
      pythonOnBuildForHost =
        buildPackages."python${lib.versions.major version}${lib.versions.minor version}";
      # gdb's configure runs `<python> <srcdir>/python/python-config.py --includes|--ldflags|
      # --exec-prefix`; for cross builds that may be a script answering for the host python.
      inherit gdbPythonConfig;
    };
  };

  gdbPythonConfig = buildPackages.writeShellScript "python-config-${pythonVersion}" ''
    case "$2" in
      --includes) echo "-I${python}/include/python${pythonVersion}" ;;
      --ldflags) echo "-L${python}/lib -lpython${pythonVersion}" ;;
      --exec-prefix) echo "${python}" ;;
      *) echo "unsupported: $*" >&2; exit 1 ;;
    esac
  '';
in
python
