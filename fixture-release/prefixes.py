"""Write the release inspector's test prefixes under the directory given.

Each prefix is a release target's install prefix for the piece `tool`, built
from hand-made ELF and PE files, so the inspector's Linux and Windows rules
run on any system without a cross toolchain. `release-inspect` in
`flake.nix` runs the inspector on each and checks its verdict.
"""

import os
import stat
import struct
import sys

STORE = "/nix/store/00000000000000000000000000000000-glibc"


def elf(machine=0x3E, interpreter=None):
    """A 64-bit little-endian ELF executable: one PT_LOAD, and a PT_INTERP
    when `interpreter` is given."""
    headers = 2 if interpreter else 1
    data_offset = 64 + 56 * headers
    body = (interpreter.encode() + b"\0") if interpreter else b""
    size = data_offset + len(body)
    out = b"\x7fELF" + bytes([2, 1, 1, 0]) + bytes(8)
    out += struct.pack(
        "<HHIQQQIHHHHHH", 2, machine, 1, 0x400000 + data_offset, 64, 0, 0, 64, 56, headers, 64, 0, 0
    )
    if interpreter:
        out += struct.pack("<IIQQQQQQ", 3, 4, data_offset, 0x400000 + data_offset, 0x400000 + data_offset, len(body), len(body), 1)
    out += struct.pack("<IIQQQQQQ", 1, 5, 0, 0x400000, 0x400000, size, size, 0x1000)
    return out + body


def pe(imports=(), plus=True, dll=False):
    """A PE file importing one function from each of `imports`: PE32+ x86-64
    when `plus`, else PE32 i386."""
    machine, magic, optional_size = (0x8664, 0x20B, 240) if plus else (0x14C, 0x10B, 224)
    entry = 8 if plus else 4
    rva = 0x1000
    # The .idata section: descriptors, then each DLL's lookup table, address
    # table, hint/name entry and name.
    descriptors = 20 * (len(imports) + 1)
    tables = b""
    entries = []
    cursor = descriptors
    for name in imports:
        hint_name = struct.pack("<H", 0) + b"Function\0"
        lookup = cursor
        address = lookup + 2 * entry
        hint = address + 2 * entry
        dll_name = hint + len(hint_name)
        thunk = struct.pack("<Q" if plus else "<I", rva + hint) + bytes(entry)
        tables += thunk + thunk + hint_name + name.encode() + b"\0"
        entries.append((rva + lookup, rva + dll_name, rva + address))
        cursor = dll_name + len(name) + 1
    section = b"".join(struct.pack("<IIIII", lookup, 0, 0, name, address) for lookup, name, address in entries)
    section += bytes(20) + tables
    raw_size = (len(section) + 0x1FF) & ~0x1FF
    section = section.ljust(raw_size, b"\0")

    characteristics = 0x0022 | (0x2000 if dll else 0)
    coff = struct.pack("<HHIIIHH", machine, 1, 0, 0, 0, optional_size, characteristics)
    if plus:
        optional = struct.pack("<HBBIIIII", magic, 14, 0, 0, raw_size, 0, 0, 0)
        optional += struct.pack("<Q", 0x140000000)
    else:
        optional = struct.pack("<HBBIIIIII", magic, 14, 0, 0, raw_size, 0, 0, 0, 0)
        optional += struct.pack("<I", 0x400000)
    optional += struct.pack("<IIHHHHHHIIIIHH", 0x1000, 0x200, 6, 0, 0, 0, 6, 0, 0, rva + raw_size, 0x200, 0, 3, 0)
    optional += struct.pack("<QQQQ" if plus else "<IIII", 0x100000, 0x1000, 0x100000, 0x1000)
    optional += struct.pack("<II", 0, 16)
    directories = [(0, 0)] * 16
    if imports:
        directories[1] = (rva, descriptors)
    optional += b"".join(struct.pack("<II", *d) for d in directories)
    assert len(optional) == optional_size
    header = struct.pack("<8sIIIIIIHHI", b".idata\0\0", raw_size, rva, raw_size, 0x200, 0, 0, 0, 0, 0xC0000040)

    dos = b"MZ" + bytes(0x3A) + struct.pack("<I", 0x40)
    headers = (dos + b"PE\0\0" + coff + optional + header).ljust(0x200, b"\0")
    return headers + section


def macho():
    """The header of a 64-bit arm64 Mach-O executable with no load commands."""
    return struct.pack("<IIIIIIII", 0xFEEDFACF, 0x0100000C, 0, 2, 0, 0, 0, 0)


def write(root, path, content, executable=False):
    path = os.path.join(root, path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(content if isinstance(content, bytes) else content.encode())
    os.chmod(path, 0o755 if executable else 0o644)


NOTICES = "share/licenses/tool/THIRD-PARTY-NOTICES"


def linux(root, binary=None, notices="tool is built from no third-party package.\n"):
    write(root, "bin/tool", binary if binary is not None else elf(), executable=True)
    if notices is not None:
        write(root, NOTICES, notices)
    write(root, "libexec/tool/helper", "#!/bin/sh\necho helper\n", executable=True)
    write(root, "share/man/man1/tool.1", ".TH TOOL 1\n")


def windows(root, imports=("KERNEL32.dll",), plus=True):
    write(root, "bin/tool.exe", pe(imports, plus=plus), executable=True)
    write(root, NOTICES, "tool is built from no third-party package.\n")


def main(out):
    def prefix(name):
        return os.path.join(out, name)

    linux(prefix("linux-good"))
    linux(prefix("linux-dynamic"), binary=elf(interpreter=STORE + "/lib/ld-linux-x86-64.so.2"))
    linux(prefix("linux-aarch64"), binary=elf(machine=0xB7))
    linux(prefix("linux-no-binary"))
    os.remove(os.path.join(prefix("linux-no-binary"), "bin/tool"))
    linux(prefix("linux-no-notices"), notices=None)
    linux(prefix("linux-empty-notices"), notices="")
    linux(prefix("linux-shebang"))
    write(prefix("linux-shebang"), "libexec/tool/helper", "#!" + STORE + "/bin/sh\necho helper\n", executable=True)
    linux(prefix("linux-store-text"))
    write(prefix("linux-store-text"), "share/tool/config", "first\nlib = " + STORE + "/lib\n")
    linux(prefix("linux-symlink"))
    os.symlink("tool", os.path.join(prefix("linux-symlink"), "bin/link"))
    linux(prefix("linux-pe"))
    write(prefix("linux-pe"), "libexec/tool/helper.exe", pe(), executable=True)

    write(prefix("darwin-macho"), "bin/tool", macho(), executable=True)
    write(prefix("darwin-macho"), NOTICES, "tool is built from no third-party package.\n")

    windows(prefix("windows-good"))
    windows(prefix("windows-pthread"), imports=("KERNEL32.dll", "libwinpthread-1.dll"))
    windows(prefix("windows-pthread-shipped"), imports=("KERNEL32.dll", "libwinpthread-1.dll"))
    write(prefix("windows-pthread-shipped"), "bin/libwinpthread-1.dll", pe(("KERNEL32.dll",), dll=True), executable=True)
    windows(prefix("windows-pthread-elsewhere"), imports=("KERNEL32.dll", "libwinpthread-1.dll"))
    write(prefix("windows-pthread-elsewhere"), "libexec/tool/libwinpthread-1.dll", pe(("KERNEL32.dll",), dll=True), executable=True)
    windows(prefix("windows-pe32"), plus=False)
    windows(prefix("windows-elf"))
    write(prefix("windows-elf"), "libexec/tool/helper", elf(), executable=True)


if __name__ == "__main__":
    main(sys.argv[1])
