import sys
import re
import typing
import subprocess
import os
from pathlib import Path

system = sys.argv[1]
python_version = sys.argv[2]
binary_path = Path(sys.argv[3])


def eprint(msg: str):
    print(msg, file=sys.stderr)

def run(args: typing.List[str], no_error=False) -> str:
    result = subprocess.run(args, capture_output=True)
    if result.returncode != 0:
        if no_error:
            eprint(result.stderr)
            eprint("WARNING: Command failed with return code {}: {}".format(result.returncode, args))
            return ''

        eprint(result.stderr)
        eprint("Command failed with return code {}: {}".format(result.returncode, args))
        sys.exit(result.returncode)
    return result.stdout.decode("utf-8")

def iter_macho_deps(exe: Path) -> typing.Iterator[Path]:
    # llvm-otool: cctools' otool only runs on macOS (wheels are built on Linux too)
    for line in run(["llvm-otool", "-L", str(exe)]).splitlines():
        line = line.strip()
        if not line:
            continue

        splited = line.split(' (', 1)
        if len(splited) != 2:
            continue

        lib_path = Path(splited[0])
        yield lib_path

def iter_elf_deps(exe: Path) -> typing.Iterator[Path]:
    result = subprocess.run(["patchelf", "--print-needed", str(exe)], capture_output=True)
    if result.returncode != 0 and b"statically linked" in result.stderr:
        return  # no dynamic dependencies at all (e.g. gdbserver on musl)
    for line in run(["patchelf", "--print-needed", str(exe)]).splitlines():
        line = line.strip()
        if not line:
            continue

        yield Path(line)


def verify_android(exe: Path):
    _, api, abi = system.split("_", 2)
    headers = run(["llvm-readelf", "-hldW", str(exe)])
    if abi != "arm64_v8a" or not re.search(r"Machine:\s+AArch64", headers):
        sys.exit(f"{exe}: expected Android ARM64")
    if "[Requesting program interpreter: /system/bin/linker64]" not in headers:
        sys.exit(f"{exe}: unexpected Android interpreter")
    runpaths = re.findall(r"\(RUNPATH\).*?\[(.*?)\]", headers)
    expected = ["${ORIGIN}/../../../../../../lib"] if exe.name == "gdb" else []
    if runpaths != expected or "(RPATH)" in headers:
        sys.exit(f"{exe}: expected DT_RUNPATH {expected}, got {runpaths}")
    loads = [line.split() for line in headers.splitlines() if line.lstrip().startswith("LOAD ")]
    if not loads or any(int(segment[-1], 16) < 16384 for segment in loads):
        sys.exit(f"{exe}: expected 16 KiB page alignment")

    # ELF note header, padded name "Android\0", then the minimum API as a little-endian uint32.
    note = subprocess.check_output(
        ["llvm-objcopy", "--only-section=.note.android.ident", "-O", "binary", str(exe), "-"]
    )
    if note[12:20] != b"Android\0" or int.from_bytes(note[20:24], "little") != int(api):
        sys.exit(f"{exe}: expected Android API {api}")

    needed = {str(dep) for dep in iter_elf_deps(exe)}
    allowed = {"libc.so", "libm.so", "libdl.so"}
    if exe.name == "gdb":
        libpython = f"libpython{python_version}.so"
        if libpython not in needed:
            sys.exit(f"{exe}: missing {libpython}")
        allowed.add(libpython)
    if needed - allowed:
        sys.exit(f"{exe}: unexpected dependencies: {sorted(needed - allowed)}")


if system.startswith("android_"):
    verify_android(binary_path)
    sys.exit(0)


# by the target system, not the build host (macOS binaries can be built on Linux)
if system.endswith("-darwin"):
    iter_deps = iter_macho_deps
else:
    iter_deps = iter_elf_deps


libpython_dependencies = {
    "3.10": {
        "linux": [
            "libpython3.10.so.1.0",
        ],
        "darwin": [
            "@executable_path/../../../../../../lib/libpython3.10.dylib",
        ],
    },
    "3.11": {
        "linux": [
            "libpython3.11.so.1.0",
        ],
        "darwin": [
            "@executable_path/../../../../../../lib/libpython3.11.dylib",
        ],
    },
    "3.12": {
        "linux": [
            "libpython3.12.so.1.0",
        ],
        "darwin": [
            "@executable_path/../../../../../../lib/libpython3.12.dylib",
        ],
    },
    "3.13": {
        "linux": [
            "libpython3.13.so.1.0",
        ],
        "darwin": [
            "@executable_path/../../../../../../lib/libpython3.13.dylib",
        ],
    },
    "3.14": {
        "linux": [
            "libpython3.14.so.1.0",
        ],
        "darwin": [
            "@executable_path/../../../../../../lib/libpython3.14.dylib",
        ],
    },
    "3.15": {
        "linux": [
            "libpython3.15.so.1.0",
        ],
        "darwin": [
            "@executable_path/../../../../../../lib/libpython3.15.dylib",
        ],
    },
}[python_version][system.split("-")[1]]

allowlist_dependencies = {
    "x86_64-linux": [
        "libm.so.6",
        "libpthread.so.0",
        "libc.so.6",
        "libdl.so.2",
        "ld-linux-x86-64.so.2",
    ],
    "aarch64-linux": [
        "libm.so.6",
        "libpthread.so.0",
        "libc.so.6",
        "libdl.so.2",
        "ld-linux-aarch64.so.1",
    ],
    "loongarch64-linux": [
        "libm.so.6",
        "libpthread.so.0",
        "libc.so.6",
        "libdl.so.2",
        "ld-linux-loongarch-lp64d.so.1",
    ],
    "s390x-linux": [
        "libm.so.6",
        "libpthread.so.0",
        "libc.so.6",
        "libdl.so.2",
        "ld64.so.1",
    ],
    "riscv64-linux": [
        "libm.so.6",
        "libpthread.so.0",
        "libc.so.6",
        "libdl.so.2",
        "ld-linux-riscv64-lp64d.so.1",
    ],
    "powerpc64le-linux": [
        "libm.so.6",
        "libpthread.so.0",
        "libc.so.6",
        "libdl.so.2",
        "ld64.so.2",
    ],
    "armv7l-linux": [
        "libm.so.6",
        "libpthread.so.0",
        "libc.so.6",
        "libdl.so.2",
        "ld-linux-armhf.so.3",
    ],
    "i686-linux": [
        "libm.so.6",
        "libpthread.so.0",
        "libc.so.6",
        "libdl.so.2",
        "ld-linux.so.2",
    ],
    # musl: libc and the dynamic loader are one library
    "x86_64-linux-musl": [
        "libc.so",
        "ld-musl-x86_64.so.1",
    ],
    "aarch64-linux-musl": [
        "libc.so",
        "ld-musl-aarch64.so.1",
    ],
    "x86_64-darwin": [
        "/usr/lib/libSystem.B.dylib",
        "/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation",
        "/usr/lib/libc++.1.dylib",
    ],
    "aarch64-darwin": [
        "/usr/lib/libSystem.B.dylib",
        "/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation",
        "/usr/lib/libc++.1.dylib",
        # zig's Mach-O linker records CoreFoundation's re-export as a direct dependency
        "/usr/lib/libobjc.A.dylib",
    ],
}[system]


def is_valid(library: str) -> bool:
    if library in allowlist_dependencies:
        return True
    if library in libpython_dependencies:
        return True

    for dep in allowlist_dependencies:
        if isinstance(dep, re.Pattern):
            if dep.match(library):
                return True

    for dep in libpython_dependencies:
        if isinstance(dep, re.Pattern):
            if dep.match(library):
                return True

    return False


for library in iter_deps(binary_path):
    library = str(library)
    if not is_valid(library):
        print("{} is not allowed".format(library), flush=True)
        os._exit(1)


def iter_macho_weak_imports(exe: Path) -> typing.Iterator[str]:
    # A weak import is an API newer than the deployment target (macOS 11.0): on an older macOS
    # it resolves to NULL and calling it crashes (e.g. pipe2 from macOS 27 made gdb segfault at
    # startup on macOS 15). Nothing we ship checks for that at runtime.
    # C++ symbols (typeinfo, vtables, ...) are weak for coalescing, not because of availability.
    for line in run(["llvm-nm", "-m", "--undefined-only", str(exe)]).splitlines():
        m = re.search(r"weak external (\S+)", line)
        if m and not m.group(1).startswith("__Z"):
            yield line.strip()


if system.endswith("-darwin"):
    weak_imports = list(iter_macho_weak_imports(binary_path))
    if weak_imports:
        for line in weak_imports:
            print("weak import is not allowed: {}".format(line), flush=True)
        os._exit(1)

os._exit(0)
