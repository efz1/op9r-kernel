#!/usr/bin/env python3
"""fix_kheaders_tar.py -- make kheaders_data.tar.xz reproducible.

gen_kheaders.sh copies the headers with cpio and tars them. cpio stamps the COPY
time into the archive (it does not preserve source mtimes), so every build would
produce a different tar -> a different kheaders.o -> a different link layout ->
a different kernel Image.

This rewrites every tar entry's mtime and recomputes the GNU-tar header checksum,
then recompresses with xz. Two modes:

  * fixed epoch (default): every entry gets the same mtime. Fully self-contained,
    fully reproducible, no external reference needed.
  * reference image: if a boot image is given, each entry's mtime is taken from the
    reference archive's own tar (matched by name; entries absent from the reference
    fall back to the epoch). Use this to reproduce a specific past artifact.

usage: fix_kheaders_tar.py <kheaders_data.tar.xz> <epoch> [reference-boot.img]
"""
import gzip
import lzma
import re
import struct
import sys


def parse_tar(t):
    """Return [(name, mtime, size)] in archive order."""
    out = []
    i = 0
    while i + 512 <= len(t):
        h = t[i : i + 512]
        name = h[0:100].rstrip(b"\x00").decode("latin1")
        if not name:
            break
        size = int(h[124:136].rstrip(b"\x00 ").decode("latin1") or "0", 8)
        mtime = int(h[136:148].rstrip(b"\x00 ").decode("latin1") or "0", 8)
        out.append((name, mtime, size))
        i += 512 + ((size + 511) // 512) * 512
    return out


def reference_mtimes(path):
    """{name: mtime} from a boot image's embedded kheaders tar ({} if unreadable)."""
    try:
        d = open(path, "rb").read()
        ks = struct.unpack_from("<I", d, 8)[0]
        blob = d[4096 : 4096 + ks]
        try:
            raw = gzip.decompress(blob)
        except Exception:
            raw = blob  # stock kernel is a raw Image, not gzip
        m = re.search(b"\xfd7zXZ\x00", raw)
        if not m:
            return {}
        tar = lzma.decompress(raw[m.start() : m.start() + 4_000_000])
        return {name: mtime for name, mtime, _ in parse_tar(tar)}
    except Exception:
        return {}


def main():
    tar_path = sys.argv[1]
    epoch = int(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2] else 0
    ref = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] else ""

    ref_map = reference_mtimes(ref) if ref else {}
    mode = "reference %s (%d entries)" % (ref, len(ref_map)) if ref_map else "fixed epoch %d" % epoch

    raw = open(tar_path, "rb").read()
    try:
        tar = lzma.decompress(raw)
    except lzma.LZMAError:
        tar = raw  # not xz-compressed: treat as a plain tar
    entries = parse_tar(tar)

    out = bytearray(tar)
    i = 0
    changed = 0
    for name, _mtime, size in entries:
        mtime = ref_map.get(name, epoch)
        new = ("%011o" % mtime).encode() + b"\x00"
        if out[i + 136 : i + 148] != new:
            out[i + 136 : i + 148] = new
            # GNU tar checksum: sum of all 512 header bytes with the chksum field
            # (bytes 148..155) treated as 8 spaces.
            chk = sum(out[i : i + 148]) + 32 * 8 + sum(out[i + 156 : i + 512])
            out[i + 148 : i + 156] = ("%06o" % chk).encode() + b"\x00 "
            changed += 1
        i += 512 + ((size + 511) // 512) * 512

    open(tar_path, "wb").write(lzma.compress(bytes(out), format=lzma.FORMAT_XZ))
    print("kheaders tar: %d entries, %d mtimes set (%s)" % (len(entries), changed, mode))


if __name__ == "__main__":
    main()
