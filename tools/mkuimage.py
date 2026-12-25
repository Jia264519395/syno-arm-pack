#!/usr/bin/env python3
"""Minimal uImage builder (kernel/ramdisk/script) without u-boot-tools."""
import sys, struct, zlib, time

def uimage(data, load, ep, name, itype, os_=5, arch=2, comp=0):
    hdr = bytearray(64)
    struct.pack_into(">I", hdr, 0, 0x27051956)          # magic
    struct.pack_into(">I", hdr, 4, 0)                    # hcrc placeholder
    struct.pack_into(">I", hdr, 8, int(time.time()))     # time
    struct.pack_into(">I", hdr, 12, len(data))           # size
    struct.pack_into(">I", hdr, 16, load)
    struct.pack_into(">I", hdr, 20, ep)
    struct.pack_into(">I", hdr, 24, zlib.crc32(data) & 0xffffffff)  # dcrc
    hdr[28] = os_      # IH_OS_LINUX
    hdr[29] = arch     # IH_ARCH_ARM
    hdr[30] = itype    # 2=kernel, 3=ramdisk, 6=script
    hdr[31] = comp
    nb = name.encode()[:31]
    hdr[32:32+len(nb)] = nb
    struct.pack_into(">I", hdr, 4, zlib.crc32(bytes(hdr)) & 0xffffffff)
    return bytes(hdr) + data

if __name__ == "__main__":
    mode = sys.argv[1]
    if mode == "kernel":
        src, dst, load, ep, name = sys.argv[2], sys.argv[3], int(sys.argv[4], 0), int(sys.argv[5], 0), sys.argv[6]
        open(dst, "wb").write(uimage(open(src, "rb").read(), load, ep, name, 2))
    elif mode == "script":
        src, dst = sys.argv[2], sys.argv[3]
        open(dst, "wb").write(uimage(open(src, "rb").read(), 0, 0, "s805-syno boot script", 6))
    else:
        raise SystemExit("usage: mkuimage.py kernel|script ...")
