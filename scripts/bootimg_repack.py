#!/usr/bin/env python3
"""bootimg_repack.py -- rebuild a boot image around a new kernel, compactly.

A boot image is a sequential layout: [header][kernel][ramdisk][second][dtb] then the
OEM trailing blob (here: the "container" of 21 FDTs + record region) and the AVB
vbmeta + footer. Shrinking the kernel moves every following section up -- leaving the
old sections where they were puts zeros at the positions the loader computes from the
header (kernel_size, page-aligned). This script re-packs:

    header(kernel_size patched) -> kernel -> ramdisk -> second -> dtb
    -> container (immediately after dtb, like the reference image) -> vbmeta
    -> zeros -> footer(original_image_size/vbmeta_offset patched)

Standard sections are page-aligned; the container follows the dtb directly and the
vbmeta is page-aligned after it. Total file size is kept identical to the stock image,
so the partition layout matches. The container and vbmeta contents are kept verbatim.

usage: bootimg_repack.py <stock boot.img> <new kernel> <out boot.img>
"""
import hashlib
import struct
import sys


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    stock, kernel, out = sys.argv[1:4]
    d = bytearray(open(stock, "rb").read())
    if d[:8] != b"ANDROID!":
        sys.exit("not an Android boot image")
    ks, ka, rs, ra, ss, sa, ta, ps, hv, _ov = struct.unpack_from("<10I", d, 8)
    if hv > 2:
        sys.exit("only boot header v0-v2 is handled, got v%d" % hv)
    k = open(kernel, "rb").read()
    if len(k) > (ks + ps - 1) // ps * ps:
        print("DOES NOT FIT: new kernel %d bytes > stock kernel slot %d bytes" % (len(k), (ks + ps - 1) // ps * ps), file=sys.stderr)
        sys.exit(2)

    def pages(n):
        return (n + ps - 1) // ps * ps

    # stock section offsets
    o_k = ps
    o_r = pages(o_k + ks)
    o_s = pages(o_r + rs)
    o_d = pages(o_s + ss)
    ds = struct.unpack_from("<I", d, 1644)[0] if hv >= 2 else 0
    o_dtb_end = o_d + ds
    f = bytes(d[-64:])
    if f[:4] != b"AVBf":
        sys.exit("no AVB footer at the end of the stock image")
    _, _, _, _ois, vo, vs = struct.unpack_from(">4sIIQQQ", f, 0)
    if vo + vs > len(d):
        sys.exit("footer vbmeta_offset out of range")
    container = bytes(d[o_dtb_end:vo])  # OEM trailing blob, kept verbatim
    vbmeta = bytes(d[vo:vo + vs])

    # new compact layout
    img = bytearray(len(d))
    img[:1664] = d[:1664]
    struct.pack_into("<I", img, 8, len(k))
    pos = ps
    img[pos:pos + len(k)] = k
    pos = pages(pos + len(k))
    img[pos:pos + rs] = d[o_r:o_r + rs]
    pos = pages(pos + rs)
    if ss:
        img[pos:pos + ss] = d[o_s:o_s + ss]
        pos = pages(pos + ss)
    if ds:
        img[pos:pos + ds] = d[o_d:o_d + ds]
        pos += ds                      # container follows the dtb directly (reference layout)
    c_start = pos
    img[pos:pos + len(container)] = container
    pos = pages(pos + len(container))
    v_start = pos
    img[pos:pos + vs] = vbmeta
    img[-64:] = d[-64:]
    struct.pack_into(">QQ", img, len(img) - 64 + 12, v_start, v_start)  # original_image_size, vbmeta_offset

    with open(out, "wb") as fp:
        fp.write(img)
    print("stock image  : %s  sha256=%s" % (stock, sha(stock)))
    print("output image : %s  sha256=%s" % (out, sha(out)))
    print("kernel       : %d -> %d bytes (%s)" % (ks, len(k), "raw Image" if k[56:60] == b"ARMd" else "compressed"))
    print("layout       : kernel@%d ramdisk@%d dtb@%d container@%d vbmeta@%d footer@%d"
          % (ps, pages(ps + len(k)), pages(pages(ps + len(k)) + rs), c_start, v_start, len(img) - 64))
    print("container    : %d bytes (verbatim), vbmeta: %d bytes (verbatim), total %d bytes (stock: %s)"
          % (len(container), vs, len(img), len(img) == len(d)))


if __name__ == "__main__":
    main()
