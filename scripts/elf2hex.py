#!/usr/bin/env python3
# Copyright 2026 Jiyong Park
# SPDX-License-Identifier: Apache-2.0
"""Split the loadable segments of an RV32 ELF into $readmemh word images.

    elf2hex.py <elf> <out_prefix>

writes <out_prefix>.itcm.hex, <out_prefix>.dtcm.hex and <out_prefix>.ahb.hex
for the regions that contain data. Addresses inside each file are word
offsets from the region base.
"""
import struct
import sys

REGIONS = {
    "itcm": (0x0000_0000, 32 * 1024),
    "dtcm": (0x2000_0000, 32 * 1024),
    "ahb":  (0x6000_0000, 64 * 1024),
}


def load_segments(path):
    with open(path, "rb") as f:
        data = f.read()
    if data[:4] != b"\x7fELF" or data[4] != 1 or data[5] != 1:
        sys.exit(f"{path}: not a little-endian ELF32 file")
    e_phoff, = struct.unpack_from("<I", data, 0x1C)
    e_phentsize, e_phnum = struct.unpack_from("<HH", data, 0x2A)
    for i in range(e_phnum):
        p_type, p_offset, _vaddr, p_paddr, p_filesz, _memsz = struct.unpack_from(
            "<IIIIII", data, e_phoff + i * e_phentsize)
        if p_type == 1 and p_filesz > 0:  # PT_LOAD
            yield p_paddr, data[p_offset:p_offset + p_filesz]


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    elf, prefix = sys.argv[1], sys.argv[2]
    images = {name: {} for name in REGIONS}
    for addr, blob in load_segments(elf):
        for offset, byte in enumerate(blob):
            a = addr + offset
            for name, (base, size) in REGIONS.items():
                if base <= a < base + size:
                    images[name][a - base] = byte
                    break
            else:
                sys.exit(f"{elf}: byte at 0x{a:08x} is outside every memory region")
    for name, img in images.items():
        if not img:
            continue
        words = {}
        for off, byte in img.items():
            words.setdefault(off >> 2, [0, 0, 0, 0])[off & 3] = byte
        with open(f"{prefix}.{name}.hex", "w") as out:
            last = None
            for w in sorted(words):
                if last is None or w != last + 1:
                    out.write(f"@{w:x}\n")
                b = words[w]
                out.write(f"{b[3]:02x}{b[2]:02x}{b[1]:02x}{b[0]:02x}\n")
                last = w


if __name__ == "__main__":
    main()
