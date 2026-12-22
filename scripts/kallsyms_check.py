#!/usr/bin/env bash
# kallsyms_check.py -- offline check of the kallsyms table embedded in vmlinux.
#
# Reads kallsyms_names/token_table/token_index straight out of the ELF image
# (addresses taken from System.map) and decodes symbol names exactly like the
# kernel does, so "are KSU/SUSFS symbols hidden?" can be answered without a device.
#
# usage: kallsyms_check.py <vmlinux> <System.map> <forbidden-regex>
# exit 0 if no symbol matches the regex, 1 otherwise (prints matches).
import re
import struct
import sys


def load_segments(f):
    f.seek(0x20)
    e_phoff = struct.unpack("<Q", f.read(8))[0]
    f.seek(0x36)
    e_phentsize, e_phnum = struct.unpack("<HH", f.read(4))
    segs = []
    for i in range(e_phnum):
        f.seek(e_phoff + i * e_phentsize)
        ph = f.read(e_phentsize)
        p_type, _flags, p_offset, p_vaddr, _paddr, p_filesz = struct.unpack(
            "<IIQQQQ", ph[:40]
        )
        if p_type == 1:  # PT_LOAD
            segs.append((p_vaddr, p_offset, p_filesz))
    return segs


def main():
    vmlinux, systemmap, pattern = sys.argv[1], sys.argv[2], sys.argv[3]
    syms = {}
    with open(systemmap) as sm:
        for line in sm:
            parts = line.split()
            if len(parts) == 3:
                syms[parts[2]] = int(parts[0], 16)

    need = [
        "kallsyms_names",
        "kallsyms_num_syms",
        "kallsyms_token_table",
        "kallsyms_token_index",
    ]
    missing = [s for s in need if s not in syms]
    if missing:
        sys.exit("System.map lacks: %s" % ", ".join(missing))

    with open(vmlinux, "rb") as f:
        segs = load_segments(f)

        def read(vaddr, n):
            for base, off, size in segs:
                if base <= vaddr < base + size:
                    f.seek(off + (vaddr - base))
                    return f.read(n)
            raise SystemExit("vaddr 0x%x not in any PT_LOAD segment" % vaddr)

        num_syms = struct.unpack("<I", read(syms["kallsyms_num_syms"], 4))[0]
        tok_index = struct.unpack("<256H", read(syms["kallsyms_token_index"], 512))
        tokens = []
        for idx in tok_index:
            addr = syms["kallsyms_token_table"] + idx
            out = bytearray()
            while True:
                c = read(addr, 1)
                if c == b"\x00":
                    break
                out += c
                addr += 1
            tokens.append(out.decode("ascii", "replace"))

        pos = syms["kallsyms_names"]
        names = []
        for _ in range(num_syms):
            (ln,) = struct.unpack("<B", read(pos, 1))
            pos += 1
            raw = read(pos, ln)
            pos += ln
            expanded = "".join(tokens[b] for b in raw)
            names.append(expanded[1:])  # strip the symbol-type char

    rx = re.compile(pattern)
    hits = sorted({n for n in names if rx.search(n)})
    print("kallsyms entries decoded: %d" % len(names))
    for probe in ("_stext", "printk", "ksu_handle_setresuid", "susfs_init"):
        print("  probe %-24s %s" % (probe, "present" if probe in names else "absent"))
    if hits:
        print("FORBIDDEN symbols still in kallsyms: %d" % len(hits))
        for h in hits[:80]:
            print("   ", h)
        sys.exit(1)
    print("OK: no symbol matches /%s/" % pattern)


if __name__ == "__main__":
    main()
