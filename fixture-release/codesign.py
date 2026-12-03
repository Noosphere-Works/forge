"""A stand-in for `codesign -v -- <path>` in the release inspector's Darwin
check, so the check runs the same with or without Nix's build sandbox, which
keeps Apple's `/usr/bin/codesign` out of reach.

It verifies what `codesign -v` verifies of an ad-hoc signed thin Mach-O file,
as forge's Darwin targets are: an embedded signature exists and ends the
file, and every code page hashes to its slot in the CodeDirectory. It does
not check special slots (Info.plist, requirements, entitlements) or
certificate chains, and refuses a fat file. On a macOS runner the inspector
uses Apple's own.
"""

import hashlib
import struct
import sys

LC_CODE_SIGNATURE = 0x1D
CODE_DIRECTORY = 0xFADE0C02
EMBEDDED_SIGNATURE = 0xFADE0CC0
HASHES = {1: hashlib.sha1, 2: hashlib.sha256}


def verify(path):
    data = open(path, "rb").read()
    if len(data) < 32 or struct.unpack_from("<I", data)[0] != 0xFEEDFACF:
        return "not a thin 64-bit Mach-O file"
    ncmds = struct.unpack_from("<I", data, 16)[0]
    offset = 32
    signature = None
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, offset)
        if cmd == LC_CODE_SIGNATURE:
            signature = struct.unpack_from("<II", data, offset + 8)
        offset += size
    if signature is None:
        return "code object is not signed at all"
    start, size = signature
    if len(data) != start + size:
        return "invalid signature (the file does not end where its signature does)"
    magic, _, count = struct.unpack_from(">III", data, start)
    if magic != EMBEDDED_SIGNATURE:
        return "invalid signature (no embedded signature blob)"
    directory = None
    for index in range(count):
        _, blob = struct.unpack_from(">II", data, start + 12 + 8 * index)
        if struct.unpack_from(">I", data, start + blob)[0] == CODE_DIRECTORY:
            directory = start + blob
            break
    if directory is None:
        return "invalid signature (no CodeDirectory)"
    (_, _, _, _, hash_offset, _, _, slots, limit, hash_size, hash_type, _, page_shift) = struct.unpack_from(
        ">IIIIIIIIIBBBB", data, directory
    )
    if hash_type not in HASHES:
        return f"unknown hash type {hash_type}"
    page = 1 << page_shift
    for slot in range(slots):
        code = data[slot * page : min((slot + 1) * page, limit)]
        expected = data[directory + hash_offset + slot * hash_size : directory + hash_offset + (slot + 1) * hash_size]
        if HASHES[hash_type](code).digest()[:hash_size] != expected:
            return "invalid signature (code or signature have been modified)"
    return None


def main(argv):
    if argv[:1] != ["-v"]:
        print("this stand-in only verifies: codesign -v [--] <path>", file=sys.stderr)
        return 2
    paths = [arg for arg in argv[1:] if arg != "--"]
    status = 0
    for path in paths:
        problem = verify(path)
        if problem:
            print(f"{path}: {problem}", file=sys.stderr)
            status = 1
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
