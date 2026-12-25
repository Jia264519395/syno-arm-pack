#!/usr/bin/env python3
"""把 raw 磁盘/分区镜像转成 Android sparse image（USB Burning Tool 的 sparse 分区格式）。

用法: mksparse.py <input.img> <output.simg> [block_size=4096]
"""
import struct
import sys

MAGIC = 0xED26FF3A
CHUNK_RAW = 0xCAC1
CHUNK_FILL = 0xCAC2
CHUNK_DONT_CARE = 0xCAC4


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    src, dst = sys.argv[1], sys.argv[2]
    blk = int(sys.argv[3]) if len(sys.argv) > 3 else 4096
    data = open(src, "rb").read()
    pad = (-len(data)) % blk
    if pad:
        data += b"\0" * pad
    total_blks = len(data) // blk
    # 每块 raw chunk 不超过 1280 个 block（USB Burning Tool 对大 sparse chunk 更友好）
    max_chunk = 1280
    chunks = []
    off = 0
    while off < len(data):
        chunk = data[off:off + max_chunk * blk]
        n = len(chunk) // blk
        chunks.append(chunk)
        off += len(chunk)
    hdr = struct.pack("<IHHHHIIII", MAGIC, 1, 0, 28, 12, blk,
                      total_blks, len(chunks), 0)
    with open(dst, "wb") as f:
        f.write(hdr)
        for chunk in chunks:
            n = len(chunk) // blk
            f.write(struct.pack("<HHII", CHUNK_RAW, 0, n, 12 + len(chunk)))
            f.write(chunk)


if __name__ == "__main__":
    main()
