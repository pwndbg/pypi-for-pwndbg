"""Check the Android ELF files shipped in GDB and LLDB wheels."""

import argparse
import re
import subprocess
import sys
from pathlib import Path


def verify_android(system: str, python_version: str, exe: Path, lldb_version: str):
    _, api, abi = system.split("_", 2)
    headers = subprocess.check_output(["llvm-readelf", "-hldW", exe], text=True)
    if abi != "arm64_v8a" or not re.search(r"Machine:\s+AArch64", headers):
        sys.exit(f"{exe}: expected Android ARM64")

    program = exe.name in {"gdb", "gdbserver", "lldb", "lldb-server"}
    interpreters = re.findall(r"\[Requesting program interpreter: (.*?)\]", headers)
    if interpreters != (["/system/bin/linker64"] if program else []):
        sys.exit(f"{exe}: unexpected Android interpreter {interpreters}")

    libpython = f"libpython{python_version}.so"
    liblldb = f"liblldb.so.{lldb_version}"
    plugin = "liblldbPluginScriptInterpreterPython.so"
    expected, required = {
        "gdb": (["${ORIGIN}/../../../../../../lib"], {libpython}),
        "gdbserver": ([], set()),
        "lldb": (["${ORIGIN}/../../../lldb/native"], {liblldb}),
        "lldb-server": ([], set()),
        liblldb: ([], set()),
        plugin: (["${ORIGIN}"], {liblldb, libpython}),
        "_lldb.abi3.so": (["${ORIGIN}"], {plugin}),
    }[exe.name]
    runpaths = re.findall(r"\(RUNPATH\).*?\[(.*?)\]", headers)
    if runpaths != expected or "(RPATH)" in headers:
        sys.exit(f"{exe}: expected DT_RUNPATH {expected}, got {runpaths}")
    loads = [line.split() for line in headers.splitlines() if line.lstrip().startswith("LOAD ")]
    if not loads or any(int(segment[-1], 16) < 16384 for segment in loads):
        sys.exit(f"{exe}: expected 16 KiB page alignment")

    # ELF note header, padded name "Android\0", then the minimum API as a little-endian uint32.
    note = subprocess.check_output(
        ["llvm-objcopy", "--only-section=.note.android.ident", "-O", "binary", exe, "-"]
    )
    if note[12:20] != b"Android\0" or int.from_bytes(note[20:24], "little") != int(api):
        sys.exit(f"{exe}: expected Android API {api}")

    needed = set(subprocess.check_output(["patchelf", "--print-needed", exe], text=True).splitlines())
    allowed = {"libc.so", "libm.so", "libdl.so"} | required
    if required - needed:
        sys.exit(f"{exe}: missing dependencies: {sorted(required - needed)}")
    if needed - allowed:
        sys.exit(f"{exe}: unexpected dependencies: {sorted(needed - allowed)}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("system")
    parser.add_argument("python_version")
    parser.add_argument("exe", type=Path)
    parser.add_argument("--lldb-version", default="")
    verify_android(**vars(parser.parse_args()))
