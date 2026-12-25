#!/usr/bin/env python3
"""Build a FAT32 boot partition image with VFAT LFN names (no mkfs.vfat/mtools needed)."""
import sys, struct

SEC = 512
RESERVED = 32
NUM_FATS = 2
FAT_SECTORS = 1024
ROOT_CLUSTER = 2
EOC = 0x0FFFFFFF

def short_name(name):
    up = name.upper()
    base, _, ext = up.partition('.')
    base = base[:8]
    ext = ext[:3]
    raw = (base.ljust(8) + ext.ljust(3)).encode('ascii')
    return raw, base, ext

def lfn_checksum(short11):
    s = 0
    for b in short11:
        s = (((s & 1) << 7) + (s >> 1) + b) & 0xFF
    return s

def lfn_entries(name, short11):
    cks = lfn_checksum(short11)
    chars = [ord(c) for c in name] + [0]
    while len(chars) % 13:
        chars.append(0xFFFF)
    n = len(chars) // 13
    ents = []
    for i in range(n, 0, -1):
        part = chars[(i-1)*13:i*13]
        e = bytearray(32)
        e[0] = i | (0x40 if i == n else 0)
        e[1:11] = struct.pack('<5H', *part[0:5])
        e[11] = 0x0F
        e[12] = 0
        e[13] = cks
        e[14:26] = struct.pack('<6H', *part[5:11])
        e[26:28] = b'\x00\x00'
        e[28:32] = struct.pack('<2H', *part[11:13])
        ents.append(bytes(e))
    return ents

def dirent(name, short11, attr, first_cluster, size, is_dir=False):
    b = bytearray(32)
    b[0:11] = short11
    b[11] = attr
    b[12:14] = b'\x00\x00'
    struct.pack_into('<H', b, 20, (first_cluster >> 16) & 0xFFFF)
    struct.pack_into('<H', b, 26, first_cluster & 0xFFFF)
    struct.pack_into('<I', b, 28, size)
    return bytes(b)

def build(files, total_mb, label, out):
    """files: list of (name, bytes)."""
    total_sectors = total_mb * 1024 * 1024 // SEC
    data_start = RESERVED + NUM_FATS * FAT_SECTORS
    clusters = total_sectors - data_start
    clusters_per_file = []
    next_free = ROOT_CLUSTER + 1
    fat = [0] * (FAT_SECTORS * SEC // 4)
    fat[0] = 0x0FFFFFF8
    fat[1] = EOC
    # root cluster
    root_entries = []
    dir_clusters = {}
    for name, data in files:
        nclust = max(1, (len(data) + SEC - 1) // SEC)
        first = next_free
        for i in range(nclust):
            fat[next_free] = next_free + 1 if i + 1 < nclust else EOC
            next_free += 1
        short11, base, ext = short_name(name)
        root_entries.extend(lfn_entries(name, short11))
        root_entries.append(dirent(name, short11, 0x20, first, len(data)))
        dir_clusters[name] = (first, nclust, data)
    # root dir is one cluster (512 bytes = 16 entries); if more, chain additional clusters
    root_bytes = b''.join(root_entries)
    extra_root = max(0, (len(root_bytes) + SEC - 1) // SEC - 1) if len(root_bytes) > SEC else 0
    # allocate extra root clusters right after files (not needed for <=16 entries; 4 files with LFN ~ 4+4+6+2+6 = 22 entries -> need 2 clusters!)
    if extra_root:
        first_extra = next_free
        for i in range(extra_root):
            fat[next_free] = next_free + 1 if i + 1 < extra_root else EOC
            next_free += 1
        fat[ROOT_CLUSTER] = first_extra
    else:
        fat[ROOT_CLUSTER] = EOC

    img = bytearray(total_sectors * SEC)
    # boot sector
    bs = bytearray(SEC)
    bs[0:3] = b'\xeb\x58\x90'
    bs[3:11] = b'MSWIN4.1'
    struct.pack_into('<H', bs, 11, SEC)
    bs[13] = 1                    # sectors per cluster
    struct.pack_into('<H', bs, 14, RESERVED)
    bs[16] = NUM_FATS
    struct.pack_into('<H', bs, 17, 0)      # root entries
    struct.pack_into('<H', bs, 19, 0)      # totsec16
    bs[21] = 0xF8
    struct.pack_into('<H', bs, 22, 0)      # fatsz16
    struct.pack_into('<H', bs, 24, 63)
    struct.pack_into('<H', bs, 26, 255)
    struct.pack_into('<I', bs, 28, 0)
    struct.pack_into('<I', bs, 32, total_sectors)
    struct.pack_into('<I', bs, 36, FAT_SECTORS)
    struct.pack_into('<H', bs, 40, 0)
    struct.pack_into('<H', bs, 42, 0)
    struct.pack_into('<I', bs, 44, ROOT_CLUSTER)
    struct.pack_into('<H', bs, 48, 1)      # fsinfo
    struct.pack_into('<H', bs, 50, 6)      # backup boot
    bs[64] = 0x80
    bs[66] = 0x29
    struct.pack_into('<I', bs, 67, 0x12345678)
    lab = label.upper().encode()[:11].ljust(11)
    bs[71:82] = lab
    bs[82:90] = b'FAT32   '
    bs[510:512] = b'\x55\xaa'
    img[0:SEC] = bs
    img[6*SEC:7*SEC] = bs
    # FSInfo
    fs = bytearray(SEC)
    struct.pack_into('<I', fs, 0, 0x41615252)
    struct.pack_into('<I', fs, 484, 0x61417272)
    struct.pack_into('<I', fs, 488, clusters - (next_free - 2))
    struct.pack_into('<I', fs, 492, next_free)
    struct.pack_into('<I', fs, 508, 0xAA550000)
    img[1*SEC:2*SEC] = fs
    img[7*SEC:8*SEC] = fs
    # FATs
    fat_bytes = struct.pack('<%dI' % len(fat), *fat)
    for i in range(NUM_FATS):
        s = (RESERVED + i * FAT_SECTORS) * SEC
        img[s:s+FAT_SECTORS*SEC] = fat_bytes[:FAT_SECTORS*SEC]
    # data helper
    def write_chain(first, data):
        cl = first
        off = 0
        while True:
            cpos = (data_start + (cl - 2)) * SEC
            chunk = data[off:off+SEC]
            img[cpos:cpos+len(chunk)] = chunk
            off += len(chunk)
            if off >= len(data):
                break
            cl = fat[cl]
    # root directory chain
    root_clusters = [ROOT_CLUSTER]
    if extra_root:
        c = fat[ROOT_CLUSTER]
        while c != EOC and c >= 2:
            root_clusters.append(c)
            c = fat[c]
    for i, cl in enumerate(root_clusters):
        chunk = root_bytes[i*SEC:(i+1)*SEC]
        cpos = (data_start + (cl - 2)) * SEC
        img[cpos:cpos+len(chunk)] = chunk
    for name, data in files:
        first, nclust, _ = dir_clusters[name]
        write_chain(first, data)
    open(out, 'wb').write(img)

if __name__ == '__main__':
    out = sys.argv[1]; total_mb = int(sys.argv[2]); label = sys.argv[3]
    files = []
    for arg in sys.argv[4:]:
        name, path = arg.split('=', 1)
        files.append((name, open(path, 'rb').read()))
    build(files, total_mb, label, out)
