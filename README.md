## Why?

This package provides **prebuilt GDB and LLDB binaries with full and reliable Python integration**, intended for use with **Pwndbg**.

System GDB/LLDB builds often struggle with modern Python environments — they may be compiled against a different ABI, 
miss Python development support, or behave inconsistently across distributions. 
This makes debugging with Pwndbg unreliable, especially in virtual environments and IDEs.

The debugger binaries shipped in these wheels are built specifically to ensure:

- predictable and stable Python interoperability
- smooth loading and runtime of Pwndbg
- IDE autocompletion and code-intelligence features that rely on Python symbols

The goal is simple: **a zero-friction debugging experience with Pwndbg**, without worrying about system debugger compatibility.

## How to use

If you're using **uv**, you can run the debuggers directly from the packages without installing anything system-wide:

```bash
uvx --from gdb-for-pwndbg gdb
```
or for LLDB:
```bash
uvx --from lldb-for-pwndbg lldb
```

## Versioning
The package version follows the format:
`{upstream_version}.post{fix_number}`
where `post{fix_number}` indicates our patch or fix release.

**Examples:**
- **GDB**
  - Upstream: `GDB 17.1`
  - Package: `gdb-for-pwndbg==17.1.0.post1`  
    *(post1 = first custom fix)*
- **LLDB**
  - Upstream: `LLDB 21.1.7`
  - Package: `lldb-for-pwndbg==21.1.7.post1`  
    *(post1 = first custom fix)*


## What is supported:
- linux (glibc 2.28>=), x86_64, aarch64, s390x, i686
- linux (glibc 2.31>=), armv7l
- linux (glibc 2.32>=), powerpc64le
- linux (glibc 2.36>=), loongarch64
- linux (glibc 2.39>=), riscv64
- linux-musl (musl 1.2>=), x86_64, aarch64 (e.g. Alpine)
- macos (11.0>=), x86_64, aarch64
- Android 11+ (API 30), arm64-v8a, CPython 3.14 (experimental GDB and LLDB builds)

### Building GDB and LLDB for Android

Build either Android wheel on Linux (x86_64 or aarch64) or macOS (Apple Silicon).
Nix fetches the NDK r26d sysroot and the [CPython Android package](https://www.python.org/downloads/android/).
The target's `androidSdkVersion` in `flake.nix` sets the minimum API for Zig
(`aarch64-linux-android.30`), the NDK libraries and the wheel tag.
`zig/android/default.nix` generates the Bionic configuration for `ZIG_LIBC`.
The build only uses files from the NDK sysroot, so the NDK tools don't have to run on the host.

```bash
nix build '.#pkgsCross.aarch64-android30.wheel-gdb-for-pwndbg.314' --print-out-paths
nix build '.#pkgsCross.aarch64-android30.wheel-lldb-for-pwndbg.314' --print-out-paths
```

For just the binaries and GDB data files, use `nix build '.#pkgsCross.aarch64-android30.gdb-for-pwndbg.314'`.

Copy the wheel to an Android shell with CPython 3.14, `libpython3.14.so` and permission to
execute files in the installation directory. Check for the [Android wheel tag](https://peps.python.org/pep-0738/#packaging)
before installing the local file.

```bash
python -m pip debug --verbose | grep cp314-cp314-android_30_arm64_v8a
python -m pip install ./gdb_for_pwndbg-*-cp314-cp314-android_30_arm64_v8a.whl
gdb -nx -batch -ex 'python import gdb, sys; print(gdb.VERSION, sys.version)'
gdbserver --version
python -m pip install ./lldb_for_pwndbg-*-cp314-cp314-android_30_arm64_v8a.whl
lldb -x -b -o 'script import lldb, sys; print(lldb.SBDebugger.GetVersionString(), sys.version)'
lldb-server version
```

GDB uses a relative `DT_RUNPATH` to find `libpython3.14.so` in the Python environment's
`lib/` directory. In a virtual environment the launcher creates a symlink there on first
use. The Python installation must resolve its own
extension dependencies, such as `libssl_python.so` for `import ssl`.

LLDB loads the base interpreter's `libpython3.14.so` before loading its Python plugin.
The plugin has a direct dependency on that library for Android's linker, so the wheel
targets CPython 3.14. Both launchers leave `LD_LIBRARY_PATH` unchanged.

The Android GDB build links libipt for decoding Intel Processor Trace data. Recording a trace
requires an Intel PT-capable target. Android app sandboxes may restrict execution and
debugging. GDB can track Linux threads even when it warns about a missing `libthread_db`.
GDB omits debuginfod on Android. GitHub Actions builds Android wheels and debug archives
for stable and development releases of both debuggers.

## Runtime lookups

The binaries are statically linked against their dependencies, so nothing is read from the
Nix store at runtime. Two libraries still look for data on the host system:

### TLS certificates (LLDB's debuginfod client: libcurl + OpenSSL)

On macOS, libcurl is built with `--with-apple-sectrust`: server certificates are verified with
the system trust store (Security framework: Keychain, MDM profiles, trust settings), the same
way as Safari or `/usr/bin/curl` do. The OpenSSL defaults below are used alongside.

On Linux (and on macOS in addition to SecTrust), OpenSSL looks up the CA certificates:

1. Environment variables, if set: `NIX_SSL_CERT_FILE` or `SSL_CERT_FILE` (a CA bundle file),
   `SSL_CERT_DIR` (`:`-separated list of hashed certificate directories).
2. Otherwise the compiled-in defaults (OpenSSL loads both):

| Platform | Default file | Default directories |
|---|---|---|
| Linux | `/etc/pki/tls/certs/ca-bundle.crt` (RHEL 7/8/9, CentOS, Fedora, Amazon Linux) | `/etc/ssl/certs` (Debian, Ubuntu, Arch, openSUSE, Fedora, Amazon Linux 2023), `/etc/pki/ca-trust/extracted/pem/directory-hash` (RHEL 9) |
| macOS | `/etc/ssl/cert.pem` (system bundle) | `/etc/ssl/certs` |

On Debian/Ubuntu the `ca-certificates` package has to be installed (minimal container images
don't have it).

To see why a debuginfod download failed, enable LLDB's verbose symbol log
(`log enable -v lldb symbol`), e.g. `curl_easy_perform() failed: SSL peer certificate or SSH
remote key was not OK`.

### Terminal descriptions (ncurses, used by GDB and LLDB)

The entry for `$TERM` is looked up in this order:

1. `$TERMINFO`
2. `~/.terminfo`
3. `$TERMINFO_DIRS`
4. `/etc/terminfo`, `/lib/terminfo`, `/usr/share/terminfo`, `/run/current-system/sw/share/terminfo` (NixOS)
5. Entries compiled into the binary, so the common terminals work even without a terminfo
   database (e.g. minimal containers): `xterm`, `xterm-256color`, `xterm-color`, `xterm-direct`,
   `screen`, `screen-256color`, `tmux`, `tmux-256color`, `linux`, `vt100`, `vt102`, `vt220`,
   `ansi`, `dumb`, `rxvt`, `rxvt-256color`, `alacritty`, `foot`, `wezterm`, `kitty`, `ghostty`,
   `contour`, `st-256color`, `putty`, `putty-256color`, `konsole`, `konsole-256color`, `gnome`,
   `gnome-256color`, `vte`, `vte-256color`, `iterm`, `iterm2`, `nsterm` (`nsterm-256color`),
   `mintty`, `cygwin`

kitty and Ghostty set `TERM=xterm-kitty` / `TERM=xterm-ghostty` and provide their own entries
through `$TERMINFO`; ncurses itself only knows them as `kitty` / `ghostty`.


## What is missing:
- windows is not supported
