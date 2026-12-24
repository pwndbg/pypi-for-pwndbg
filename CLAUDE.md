# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Purpose

This repo builds **prebuilt GDB and LLDB binaries** packaged as Python wheels (`gdb-for-pwndbg`, `lldb-for-pwndbg`) for use with Pwndbg. The wheels bundle the debugger binaries with reliable Python integration across a wide range of Linux distros and macOS.

## Build System

All builds are driven by **Nix flakes** (`flake.nix`). You need Nix with flakes enabled.

### Key Nix attributes

```
# Stable builds
wheel-gdb-for-pwndbg.<py_version>        # e.g. .312
wheel-lldb-for-pwndbg.<py_version>

# Dev builds (from upstream git)
wheel-gdb_dev-for-pwndbg.<py_version>
wheel-lldb_dev-for-pwndbg.<py_version>
```

`<py_version>` is one of `310 311 312 313 314 315`. Android GDB supports only `314` (see `gdbPythonVersions` in `flake.nix`).

**Important — GDB is per-Python, LLDB is not.** GDB wheels are tagged for a specific CPython ABI (`cp312-...`), so you build one wheel per Python version. LLDB wheels are built as a single **`abi3`** wheel that works across all Python versions at runtime (see "LLDB dynamic script interpreter" below). The LLDB attributes still take a `<py_version>` because the *build* links against a concrete libpython, but the produced wheel is Python-version-agnostic.

### Build commands

```bash
# Build a GDB wheel for Python 3.12
nix build '.#wheel-gdb-for-pwndbg.312'

# Build with a debug tarball (includes unstripped binary)
nix build '.#wheel-gdb-for-pwndbg.312.debug'

# Build LLDB wheel for Python 3.13
nix build '.#wheel-lldb-for-pwndbg.313'

# Build a GDB for Python 3.12
nix build '.#gdb-for-pwndbg.312'

# Build a LLDB for Python 3.12
nix build '.#lldb-for-pwndbg.312'

# Format Nix files
nix fmt
```

For cross-compilation (all targets can be built on aarch64-linux, macOS included):
```bash
nix build '.#packages.aarch64-linux.pkgsCross.gnu64.wheel-gdb-for-pwndbg.312'
nix build '.#packages.aarch64-linux.pkgsCross.aarch64-darwin.wheel-gdb-for-pwndbg.312'
nix build '.#packages.aarch64-linux.pkgsCross.x86_64-darwin.wheel-lldb-for-pwndbg.312'
```
`pkgsCross.x86_64-darwin` is defined in `flake.nix` (nixpkgs 26.11 dropped x86_64-darwin and its
example); it sets `allowDeprecatedx86_64Darwin = "force"` and `allowUnsupportedSystem` for that
package set only. There is no native `packages.x86_64-darwin` anymore.

## Tests

Tests use pytest + Docker to verify installed wheels on real distro images:

```bash
pytest -vvv tests/test_images.py
# Run single distro test:
pytest -vvv tests/test_images.py -k "ubuntu_22.04"
```

## CI

`.github/workflows/pypi.yml` cross-builds every target on `ubuntu-24.04-arm` (one matrix entry per `packages.aarch64-linux.pkgsCross.<target>`). `build-gdb.yml` reads each target's supported Python versions from the flake. The GDB matrix includes `aarch64-android30` (CPython 3.14). `build-lldb.yml` builds only 310 (abi3).

The patched zig (`packages.<system>.zig`) is the same derivation for every target. The `zig-cache` job builds it once and stores just its closure (~80 MB, a `file://` binary cache via `nix copy`) in the GitHub Actions cache under `zig-<drv hash>`; the build jobs restore it and `nix copy --no-check-sigs --from` it before building. Nothing else is cached. GitHub's cache is scoped per ref, so a tag run builds zig once (unless the default branch already has that key).

## Versioning and Releases

Version format: `{upstream_version}.post{N}` (stable) or `{upstream_version}.dev{YYMMDD}` (dev).

Releases are triggered by pushing git tags:
- `gdb-*` → publishes `gdb-for-pwndbg` stable
- `lldb-*` → publishes `lldb-for-pwndbg` stable
- `gdb_dev-*` → publishes `gdb-for-pwndbg` dev build
- `lldb_dev-*` → publishes `lldb-for-pwndbg` dev build

## Architecture

### Build pipeline per package

1. **`gdb_for_pwndbg/gdb.nix`** / **`lldb_for_pwndbg/lldb.nix`**: Builds the debugger binary from source.
   - Everything is compiled with Zig as CC (via `zig/`, stdenvs `portableStdenv` / `portableStaticStdenv` in `flake.nix`): on **Linux** it enforces glibc 2.28 (2.32 ppc64le, 2.36 loongarch64) and links all dependencies statically except glibc itself; on **macOS** it targets macOS 11.0 with zig's own libSystem stubs and a statically linked libc++. All the `*-static` dependencies (ncurses, libxml2, openssl, curl, expat, libedit, …) are defined in the `overlay` in `flake.nix`.
   - **macOS is also cross-built from Linux**: `replaceCrossStdenv` (nixpkgs config, `flake.nix`) swaps nixpkgs' darwin cross stdenv (clang + cctools + apple-sdk, which doesn't even evaluate on Linux) for the zig one. The same zig toolchain is used for native macOS builds.
   - **Python on macOS and linux-musl** comes from python-build-standalone (`python_pbs/`, `targetPython` in `flake.nix`), not nixpkgs: CPython can't be cross-built for macOS, nixpkgs' musl cross build fails in its dependencies, and only headers + libpython are needed. gdb gets a script standing in for python-config (`gdbPythonConfig`); LLDB's cmake uses a build-machine Python of the same version (`pythonOnBuildForHost`).
   - **LLDB** is built with `LLDB_ENABLE_DYNAMIC_SCRIPTINTERPRETERS=ON` and the Python limited API, so nothing links libpython (see "LLDB dynamic script interpreter" below). This is what makes the single `abi3` wheel work across Python versions.

2. **`gdb_for_pwndbg/wheel.nix`** / **`lldb_for_pwndbg/wheel.nix`**: Wraps the built binary into a Python wheel.
   - Copies the binary into `src/<pkg>/_vendor/bin/`.
   - **GDB**: uses `patchelf` / `llvm-install-name-tool` to point at `libpython` resolved from the venv's `lib/` directory (`$ORIGIN/../../../../../../lib`, 6 levels up in the installed wheel path).
   - **LLDB**: puts liblldb, `liblldbPluginScriptInterpreterPython` and `_lldb.abi3.so` side by side in `src/lldb/native/` (`$ORIGIN` / `@loader_path` references, `lldb` points there with `$ORIGIN/../../../lldb/native` / `@executable_path/...`). Checks that the plugin leaves only `Py*` symbols undefined and (Linux) that it exports only its entry points and the `lldb` executable nothing. Emits an `abi3` wheel (`...-<minpy>-abi3-...`).
   - Strips Nix store references with `nuke-refs`.
   - **macOS**: only llvm tools (`llvm-install-name-tool`, `llvm-otool`, `llvm-strip`) and `rcodesign`, since cctools/sigtool only run on macOS. `macho-align-strtab.py` re-aligns the string tables the llvm tools leave 4-byte aligned (dyld rejects such dylibs: "mis-aligned LINKEDIT string pool"), then everything is re-signed ad-hoc with `rcodesign` (gdb with `gdb.entitlements`). The LLDB wheel also ships `lldb-argdumper` next to liblldb (macOS `process launch` needs it for shell expansion).
   - Runs `verify.py` to assert no forbidden dynamic dependencies remain.
   - Calls `python3 setup.py bdist_wheel` to produce the `.whl`.

3. **Entry points** (console scripts declared in each `setup.py`):
   - `gdb` → `gdb_for_pwndbg/src/gdb_for_pwndbg/gdb.py`, `gdbserver` → `gdbserver.py`
   - `lldb` → `lldb_for_pwndbg/src/lldb_for_pwndbg/lldb.py`, `lldb-server` → `lldb_server.py`
   - All set `PYTHONPATH`/`PYTHONHOME`/`PYTHONNOUSERSITE` from the current interpreter, then `os.execve` the bundled binary. On Linux they resolve the dynamic loader from `/proc/self/maps` (per-arch table) and invoke it explicitly, because the binary's interpreter was patched out.
   - **GDB** (`gdb.py`): symlinks `libpython*.so/.dylib` into the venv's `lib/` if missing (`check_lib_python`), and injects `--data-directory`.
   - **LLDB** (`lldb.py`): finds the current `libpython` and exports its path as `LLDB_PYTHON_LIBRARY`, which liblldb `dlopen`s (`RTLD_GLOBAL`) before loading its Python plugin. On Linux it also points `LLDB_DEBUGSERVER_PATH` at the bundled `lldb-server`.

### LLDB dynamic script interpreter (one LLDB build, any Python ≥ 3.10)

- With `LLDB_ENABLE_DYNAMIC_SCRIPTINTERPRETERS=ON` the Python script interpreter (incl. the SWIG wrapper) is a separate plugin, `liblldbPluginScriptInterpreterPython.so/.dylib`, linked with the Python C API left undefined (`-z undefs` on Linux, `-undefined dynamic_lookup` on macOS). liblldb doesn't link libpython: at startup PluginManager loads `liblldbPlugin*` from liblldb's directory, and before that liblldb `dlopen`s libpython from `$LLDB_PYTHON_LIBRARY` (`RTLD_GLOBAL`).
- `_lldb.abi3.so` is an empty library (`lldb-python-module.c`, built in `lldb.nix`) depending on the plugin (Linux: `patchelf --add-needed` in `wheel.nix`, macOS: linked against it): upstream symlinks `_lldb` to the plugin, wheels can't hold symlinks and a copy would load the plugin twice. Python finds `PyInit__lldb` in the dependency.
- `lldb-no-fflush-input.patch`: `SetStdHandle` no longer `fflush`es the input it hands to Python as `sys.stdin`; musl drops the buffered input of a pipe there, so everything after the first `script` of `-o` commands was lost.
- `lldb-no-exclude-libs.patch`: zig rejects `--exclude-libs` and `--unresolved-symbols`. The tools link lldbHost/lldbUtility/LLVMSupport statically on top of liblldb; without hiding them the executable exports its (never initialized) copies and the plugin binds to them (segfault in `HostInfoBase::GetShlibDir`). The patch gives the tools a version script exporting only `_IO_stdin_used*` (glibc; a pattern since musl has none) instead (zig needs `zig/patches/elf-exe-version-script.patch` to pass it for executables), uses `-z undefs` for the plugin and links the terminfo library its static libedit needs. The plugin gets a version script too, exporting only `lldb_initialize_`/`lldb_terminate_ScriptInterpreterPython` and `PyInit__lldb`: liblldb loads it `RTLD_GLOBAL`, and its static libedit/ncurses symbols (`read_history`, `rl_*`, ...) interposed Python's GNU readline module (`read_history_file` on an empty file: `OSError: [Errno 22]`).
- Cross builds: `LLVM_NM` points at the build machine's `llvm-nm` (lists the symbols liblldb exports for the plugin).
- `libpython_loader_gdb/` is a leftover, unused.

### `zig/` directory

Custom Nix derivations that create a Zig-based toolchain (cc-wrapper + bintools-wrapper + stdenv) for every target. zig is nixpkgs' `zig_0_17` built from source with patches in `zig/patches/` for its Mach-O linker (`macho-bind-addend.patch`: per-entry bind addends; `macho-flat-namespace.patch`: `-flat_namespace`) and its ELF lld invocation (`elf-exe-version-script.patch`: pass `--version-script` for executables too, needed by LLDB).

macOS specifics (`zig/default.nix`):
- bintools are llvm tools (`zig/bintools-darwin.nix`), no libc / apple-sdk in the wrappers;
- frameworks (`-F`) and headers zig lacks (`-idirafter`, e.g. `mach/mach_vm.h`) come from the raw Apple SDK (`apple-sdk.src`), plus `libobjc.tbd` (re-exported by CoreFoundation); the SDK path is exposed as `stdenv.cc.cc.darwinSdkroot` (LLDB passes it as `CMAKE_FRAMEWORK_PATH`);
- zig's own libc headers are searched before the packages' `-isystem` dirs (and clang drops a `-I` that is also given as `-isystem`), hence libiconv-static's setup hook adds `-I` for a separate `include/gnu-iconv` dir.
- zig's libc headers and `libSystem.tbd` come from the newest macOS SDK, but we target macOS 11.0: autoconf's `AC_CHECK_FUNCS` (link-only) "finds" newer APIs, and clang weak-imports them, so they are NULL on older macOS. gdb is built with `-Werror=unguarded-availability` and has `pipe2` (macOS 27) / `strchrnul` (macOS 15.4) forced off in `preConfigure` (gdb 18.1.0.post4 segfaulted at startup on macOS < 27 because of `pipe2`).

Other overlay workarounds for macOS targets: `fixDarwinDylibNames` meta, `zstd-static` (no host grep), `openssl-static` (`darwin64-x86_64-cc`, no re-signing), `gmp-static` on x86_64-darwin (`--disable-assembly`: zig rejects its 1-byte branch relocations), curl `--with-apple-sectrust`.

### `verify.py` (in each package)

Sanity-checks the built binary's dynamic dependencies against a strict allowlist (only glibc system libraries + the correct `libpython`). Fails the Nix build if any unexpected `.so`/`.dylib` dependency is found. For macOS, gdb's `verify.py` also rejects weak imports (`llvm-nm -m`, C++ `__Z*` symbols excepted): an API newer than the deployment target.

### Runtime lookups of the static libraries

Documented for users in `README.md` ("Runtime lookups"): OpenSSL's default CA file/dirs are set in `openssl-static`'s `postPatch` (Linux: `/etc/pki/tls/certs/ca-bundle.crt` + hashed `/etc/ssl/certs`, `/etc/pki/ca-trust/extracted/pem/directory-hash`; macOS: `/etc/ssl/cert.pem`, plus SecTrust in curl); `ncurses-static` has terminfo entries compiled in (`--with-fallbacks`) behind the on-disk database. LLDB shows debuginfod failures only with `log enable -v lldb symbol`.

### `gdb_for_pwndbg/patches/` / `lldb_for_pwndbg/patches/`

Source-level patches applied during the Nix build (cross-compilation fixes, color fixes, etc.).

## Updating Versions

To update upstream versions, edit `flake.nix`:
- `fun_gdb` / `fun_gdb_dev` for GDB
- `fun_lldb` / `fun_lldb_dev` for LLDB

Update `version`, `pypiVersion`, and the `src` hash (use `nix-prefetch-url` or `nix-prefetch-git`).

python-build-standalone versions/hashes for macOS and linux-musl (aarch64 + x86_64, keyed by triple) are in `python-pbs` in `flake.nix` (3.10 only exists up to release `20261009`).

## Supported targets

- Linux glibc ≥ 2.28: x86_64, aarch64, s390x, i686
- Linux glibc ≥ 2.31: armv7l · ≥ 2.32: powerpc64le · ≥ 2.36: loongarch64 · ≥ 2.39: riscv64
- Linux musl ≥ 1.2: x86_64, aarch64 (`pkgsCross.musl64`, `pkgsCross.aarch64-multiplatform-musl`; `musllinux_1_2_*` wheels)
- macOS ≥ 11.0: x86_64, aarch64
- Android API 30+ on arm64-v8a (`pkgsCross.aarch64-android30`, GDB with CPython 3.14)
- **Not** supported: Windows