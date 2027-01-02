#!/usr/bin/env python3
"""Let opendirectoryd create accounts without Secure Tokens.

macOS gives every account that may have one a Secure Token when its password is set. That needs the Secure Enclave,
which does not work here. APFS of iPadOS cannot even list the unlock records of a volume, and opendirectoryd passes
the NULL result to CFArrayGetCount(). It crashes in the middle, and the new account stays without a password.

This makes _plistfile_attrs_is_eligible_for_sepCredential() of its PlistFile module answer "no" for every account.
opendirectoryd then stores only the password hash, as it does for accounts with ";DisabledTags;SecureToken".
The new cdhash has to go into the static trustcache.
"""
from __future__ import annotations

import argparse
import struct
import sys

from patch_xprotect_service import CPU_TYPE_ARM64, FAT_MAGIC, _find_section_and_cs, _refresh_cd_hashes

CPU_SUBTYPE_ARM64E = 2
FUNC = b"__plistfile_attrs_is_eligible_for_sepCredential"
PACIBSP = 0xD503237F
ANSWER_NO = (0x52800000, 0xD65F03C0)  # mov w0, #0; ret


def _file_offset(buf: bytes, name: bytes) -> int:
    """File offset of the function with this name, from the symbol table."""
    segments, symtab = [], None
    off = 32
    for _ in range(struct.unpack_from("<I", buf, 16)[0]):
        cmd, size = struct.unpack_from("<II", buf, off)
        if cmd == 0x19:  # LC_SEGMENT_64
            segments.append(struct.unpack_from("<QQQQ", buf, off + 24))
        elif cmd == 0x2:  # LC_SYMTAB
            symtab = struct.unpack_from("<IIII", buf, off + 8)
        off += size
    if symtab is None:
        raise ValueError("Missing LC_SYMTAB")
    symoff, nsyms, stroff, _ = symtab
    values = set()
    for i in range(nsyms):
        strx, kind, _, _, value = struct.unpack_from("<IBBHQ", buf, symoff + 16 * i)
        start = stroff + strx
        if kind & 0xE == 0xE and not kind & 0xE0 and buf[start : start + len(name) + 1] == name + b"\0":
            values.add(value)
    if len(values) != 1:
        raise ValueError(f"Expected 1 symbol {name.decode()}, found {len(values)}")
    value = values.pop()
    for vmaddr, _, fileoff, filesize in segments:
        if vmaddr <= value < vmaddr + filesize:
            return fileoff + value - vmaddr
    raise ValueError(f"{name.decode()} is outside of all segments")


def _patch_slice(orig: bytes) -> bytes:
    buf = bytearray(orig)
    _, _, _, (cs_off, _) = _find_section_and_cs(buf)
    off = _file_offset(orig, FUNC)
    words = struct.unpack_from("<2I", buf, off)
    if words == ANSWER_NO:
        dirty, state = [], "already patched"
    elif words[0] == PACIBSP:
        struct.pack_into("<2I", buf, off, *ANSWER_NO)
        dirty, state = [off, off + 4], f"patched @ {off:#x}"
    else:
        raise ValueError(f"Unexpected code at {off:#x}: {words[0]:#010x} {words[1]:#010x}")
    cdhashes = _refresh_cd_hashes(orig, buf, cs_off, dirty)
    print(f"  [arm64e] {state}, cdhash={cdhashes[0]}")
    return bytes(buf)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("input", help="Path to the PlistFile module of opendirectoryd")
    ap.add_argument("-o", "--output", required=True, help="Output path (may equal input)")
    args = ap.parse_args()

    raw = open(args.input, "rb").read()
    if struct.unpack_from(">I", raw, 0)[0] != FAT_MAGIC:
        sys.exit(f"Not a universal binary: {args.input}")
    out, patched = bytearray(raw), 0
    for i in range(struct.unpack_from(">I", raw, 4)[0]):
        cputype, cpusubtype, off, size, _ = struct.unpack_from(">5I", raw, 8 + 20 * i)
        # A12 loads the plain arm64e slice, not arm64e.x1 or x86_64
        if cputype == CPU_TYPE_ARM64 and cpusubtype & 0xFF == CPU_SUBTYPE_ARM64E:
            out[off : off + size] = _patch_slice(raw[off : off + size])
            patched += 1
    if patched != 1:
        sys.exit(f"Expected 1 arm64e slice in {args.input}, found {patched}")
    open(args.output, "wb").write(out)


if __name__ == "__main__":
    main()
