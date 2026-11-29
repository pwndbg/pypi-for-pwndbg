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
- linux-musl (musl 1.2>=), x86_64, aarch64 — GDB only (e.g. Alpine)
- macos (11.0>=), x86_64, aarch64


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
- LLDB for linux-musl
- windows is not supported
