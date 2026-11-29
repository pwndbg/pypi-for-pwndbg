"""Re-align the string table of 64-bit Mach-O files rewritten by llvm-objcopy tools.

llvm-strip / llvm-install-name-tool (LLVM 21, 22) put the string table right after the
indirect symbol table (4-byte entries), so with an odd number of those it is only 4-byte
aligned; dyld refuses such dylibs: "mis-aligned LINKEDIT string pool". cctools'
install_name_tool pads it to 8 bytes. This does the same: shifts the string table by 4 bytes
and drops the code signature behind it (sign the files afterwards, e.g. with rcodesign).

usage: macho-align-strtab.py FILE...
"""

import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
LC_SEGMENT_64 = 0x19
LC_SYMTAB = 0x2
LC_CODE_SIGNATURE = 0x1D


def fix(path: str) -> None:
    data = bytearray(open(path, "rb").read())
    if len(data) < 32 or struct.unpack_from("<I", data, 0)[0] != MH_MAGIC_64:
        return  # not a thin 64-bit Mach-O (fat files aren't produced here)

    ncmds, sizeofcmds = struct.unpack_from("<II", data, 16)
    symtab = linkedit = codesig = None
    off = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd == LC_SYMTAB:
            symtab = off
        elif cmd == LC_SEGMENT_64 and data[off + 8 : off + 24].rstrip(b"\0") == b"__LINKEDIT":
            linkedit = off
        elif cmd == LC_CODE_SIGNATURE:
            codesig = off
        off += cmdsize

    if symtab is None or linkedit is None:
        return
    stroff, strsize = struct.unpack_from("<II", data, symtab + 16)
    pad = -stroff % 8
    if pad == 0:
        return

    linkedit_fileoff = struct.unpack_from("<Q", data, linkedit + 40)[0]
    strend = stroff + strsize
    if codesig is not None:
        sig_off, sig_size = struct.unpack_from("<II", data, codesig + 8)
        if sig_off < strend or sig_off + sig_size != len(data):
            sys.exit(f"{path}: unexpected layout behind the string table")
        # drop LC_CODE_SIGNATURE: move the following load commands up, zero the freed bytes
        size = struct.unpack_from("<I", data, codesig + 4)[0]
        end = 32 + sizeofcmds
        data[codesig : end - size] = data[codesig + size : end]
        data[end - size : end] = bytes(size)
        struct.pack_into("<II", data, 16, ncmds - 1, sizeofcmds - size)
        if symtab > codesig:
            symtab -= size
        if linkedit > codesig:
            linkedit -= size
    elif strend != len(data):
        sys.exit(f"{path}: the string table isn't the last thing in the file")

    data = data[:stroff] + bytes(pad) + data[stroff:strend]
    struct.pack_into("<I", data, symtab + 16, stroff + pad)

    # __LINKEDIT: filesize up to the new end of file, vmsize page-rounded
    filesize = len(data) - linkedit_fileoff
    struct.pack_into("<Q", data, linkedit + 48, filesize)
    vmsize = struct.unpack_from("<Q", data, linkedit + 32)[0]
    struct.pack_into("<Q", data, linkedit + 32, max(vmsize, -(-filesize // 0x4000) * 0x4000))

    open(path, "wb").write(data)
    print(f"{path}: string table aligned (+{pad})")


for p in sys.argv[1:]:
    fix(p)
