#!/usr/bin/env bash
# 打包可直接导入 Amlogic USB Burning Tool 的 S805 线刷包。
#
# 玩客云（OneCloud / WS1608 eMMC）：
#   U-Boot 底包（hzyitc/u-boot eMMC.burn.img）
#   + FAT32 boot 分区（boot.scr + zImage(uImage) + rd.bin + DTB）
#   → s805-onecloud-ds116-dsm.burn.img
#
# 赚钱宝二代（WS1508）：
#   U-Boot 底包（dann2333/ws1508-armbian ws1508-uboot.burn.img，支持 NAND + eMMC）
#   NAND 版：boot 分区写 Android boot.img（uImage kernel + 裸 LZMA initrd + DTB），
#            U-Boot boot_nand 用 imgread kernel boot + bootm 启动
#            → s805-zqb2-nand-ds216j-dsm.burn.img
#   eMMC 版：boot 分区写 FAT32（与玩客云相同），U-Boot boot_emmc 加载 boot.scr
#            → s805-zqb2-emmc-ds216j-dsm.burn.img
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SELF_DIR}/lib/board.sh"
. "${SELF_DIR}/common.sh"

load_board_profile "${1:-}"
[ "${KERNEL_ARCH}" = "arm" ] && [ "${SOC_FAMILY}" = "meson8b" ] || die "pack-burn-s805 只支持 S805/meson8b 板卡"

TOOLS_DIR="${BUILD_ROOT}/tools"
AMLIMG="${AMLIMG:-${TOOLS_DIR}/AmlImg}"
CACHE_DIR="${BUILD_ROOT}/cache"

need_cmd curl sha1sum sha256sum python3

fetch_verified() {
  local url="$1" out="$2" want="$3"
  mkdir -p "$(dirname "${out}")"
  if [ -f "${out}" ] && [ "$(sha256sum "${out}" | awk '{print $1}')" = "${want}" ]; then
    return 0
  fi
  msg "downloading $(basename "${out}")"
  curl -L --fail --retry 3 -o "${out}.tmp" "${url}"
  local got
  got="$(sha256sum "${out}.tmp" | awk '{print $1}')"
  [ "${got}" = "${want}" ] || { rm -f "${out}.tmp"; die "sha256 mismatch for ${out}: got ${got}, want ${want}"; }
  mv -f "${out}.tmp" "${out}"
}

# AmlImg v0.3.1 (linux/amd64, BSD-3-Clause, https://github.com/hzyitc/AmlImg)
if [ ! -x "${AMLIMG}" ]; then
  fetch_verified "https://github.com/hzyitc/AmlImg/releases/download/v0.3.1/AmlImg_v0.3.1_linux_amd64" \
    "${AMLIMG}" "b4c72e35b3ff45fb76c6ed2fd7b4b9235a73cd8558b2b432af3efd5aac78f622"
  chmod +x "${AMLIMG}"
fi
export AMLIMG

boot_img="${BOARD_OUT_DIR}/boot.img"
[ -f "${boot_img}" ] || die "missing ${boot_img} (先跑 ./build.sh bootimg ${BOARD_ID})"
[ "$(stat -c%s "${boot_img}")" -eq $((BOOT_PART_SIZE_MB * 1024 * 1024)) ] || die "unexpected boot.img size"

make_sparse() {
  python3 "${SELF_DIR}/../tools/mksparse.py" "$1" "$2" 4096
}

add_boot_partition_eMMC() {
  local work="$1" base="$2" out="$3"
  rm -rf "${work}"; mkdir -p "${work}"
  "${AMLIMG}" unpack "${base}" "${work}" >/dev/null
  make_sparse "${boot_img}" "${work}/boot.simg"
  printf 'sha1sum %s' "$(sha1sum "${work}/boot.simg" | awk '{print $1}')" > "${work}/boot.VERIFY"
  cat >> "${work}/commands.txt" <<'EOT'
PARTITION:boot:sparse:boot.simg
VERIFY:boot:normal:boot.VERIFY
EOT
  "${AMLIMG}" pack "${out}" "${work}" >/dev/null
}

verify_package() {
  local out="$1" want_boot_type="$2"
  local vdir="${BUILD_ROOT}/verify-burn-$$"
  rm -rf "${vdir}"
  "${AMLIMG}" unpack "${out}" "${vdir}" >/dev/null
  for want in DDR.USB UBOOT_COMP.USB bootloader.PARTITION resource.PARTITION boot.PARTITION; do
    if ! compgen -G "${vdir}/*.${want}" >/dev/null && ! compgen -G "${vdir}/*.${want}.sparse" >/dev/null; then
      rm -rf "${vdir}"; die "packed image missing ${want}: ${out}"
    fi
  done
  if [ "${want_boot_type}" = "normal" ]; then
    compgen -G "${vdir}/*.boot.PARTITION" >/dev/null || { rm -rf "${vdir}"; die "missing raw boot.PARTITION"; }
  else
    compgen -G "${vdir}/*.boot.PARTITION.sparse" >/dev/null || { rm -rf "${vdir}"; die "missing sparse boot.PARTITION"; }
  fi
  rm -rf "${vdir}"
  msg "verified: $(basename "${out}") ($(stat -c%s "${out}") bytes, sha256 $(sha256sum "${out}" | awk '{print $1}'))"
}

build_nand_boot_andr() {
  local out="$1"
  local kernel="${BOARD_OUT_DIR}/zImage"
  [ -f "${kernel}" ] || kernel="${KERNEL_UIMAGE}"
  local rd="${BOARD_OUT_DIR}/rd.bin"
  local dtb="${BOARD_OUT_DIR}/${DTB_NAME}"
  [ -f "${dtb}" ] || dtb="${KERNEL_DTB_OUT}"
  for f in "${kernel}" "${rd}" "${dtb}"; do [ -f "${f}" ] || die "missing ${f}"; done
  python3 - "${kernel}" "${rd}" "${dtb}" "${out}" <<'PY'
import struct, sys
kernel_p, rd_p, dtb_p, out_p = sys.argv[1:5]
kernel = open(kernel_p, 'rb').read()
rd = open(rd_p, 'rb').read()
dtb = open(dtb_p, 'rb').read()
page = 2048
if kernel[:4] != b'\x27\x05\x19\x56':
    sys.exit(f'kernel is not legacy uImage: {kernel_p}')
if rd[:4] == b'\x27\x05\x19\x56':
    hsz = struct.unpack('>I', rd[12:16])[0]
    if len(rd) != 64 + hsz:
        sys.exit('uImage ramdisk size mismatch')
    rd = rd[64:]
if dtb[:4] != b'\xd0\x0d\xfe\xed':
    sys.exit('dtb magic bad')
def pad(b):
    return b + b'\x00' * (-len(b) % page)
hdr = b'ANDROID!'
hdr += struct.pack('<10I', len(kernel), 0x01008000, len(rd), 0x08000000,
                   len(dtb), 0x01f00000, 0x00000100, page, 0, 0)
hdr += b'ws1508'.ljust(16, b'\x00')
hdr += b''.ljust(512, b'\x00')
hdr += struct.pack('<8I', *([0] * 8))
with open(out_p, 'wb') as f:
    f.write(pad(hdr)); f.write(pad(kernel)); f.write(pad(rd)); f.write(pad(dtb))
print(f'boot.andr: kernel={len(kernel)} ramdisk={len(rd)} dtb={len(dtb)} total={len(pad(hdr))+len(pad(kernel))+len(pad(rd))+len(pad(dtb))}')
PY
}

case "${BOARD_ID}" in
  s805-onecloud)
    base="${CACHE_DIR}/uboot-onecloud/eMMC.burn.img"
    fetch_verified "https://github.com/hzyitc/u-boot/releases/download/build-20221028-0940/eMMC.burn.img" \
      "${base}" "d33d979d23b8a607447c5af424b1e24003820e7e159e540c7f47c89d45cdc491"
    out="${BOARD_OUT_DIR}/s805-onecloud-${DSM_MODEL,,}-dsm.burn.img"
    add_boot_partition_eMMC "${BUILD_ROOT}/burn-onecloud" "${base}" "${out}"
    verify_package "${out}" sparse
    ;;
  s805-zqb2)
    base="${CACHE_DIR}/uboot-ws1508/ws1508-uboot-dsm.burn.img"
    if [ -f "${PROJECT_DIR}/prebuilt/ws1508-uboot-dsm.burn.img" ]; then
      mkdir -p "$(dirname "${base}")"
      cp -f "${PROJECT_DIR}/prebuilt/ws1508-uboot-dsm.burn.img" "${base}"
    else
      fetch_verified "https://github.com/Jia264519395/syno-arm-pack/releases/download/s805-dsm-v1/ws1508-uboot-dsm.burn.img" \
        "${base}" "2737d57123e120416b3aa2749bdc5f634cbc215196f703d3de2a6629976f0690"
    fi
    # NAND: bootloader + Android boot.img in vendor "boot" partition
    nand_dir="${BUILD_ROOT}/burn-zqb2-nand"
    rm -rf "${nand_dir}"; mkdir -p "${nand_dir}"
    "${AMLIMG}" unpack "${base}" "${nand_dir}" >/dev/null
    build_nand_boot_andr "${nand_dir}/boot.andr"
    printf 'sha1sum %s' "$(sha1sum "${nand_dir}/boot.andr" | awk '{print $1}')" > "${nand_dir}/boot.VERIFY"
    cat > "${nand_dir}/commands.txt" <<'EOT'
USB:DDR:normal:0.DDR.USB
USB:UBOOT_COMP:normal:1.UBOOT_COMP.USB
ini:aml_sdc_burn:normal:2.aml_sdc_burn.ini
conf:platform:normal:3.platform.conf
PARTITION:bootloader:normal:4.bootloader.PARTITION
VERIFY:bootloader:normal:5.bootloader.VERIFY
PARTITION:resource:normal:6.resource.PARTITION
VERIFY:resource:normal:7.resource.VERIFY
PARTITION:boot:normal:boot.andr
VERIFY:boot:normal:boot.VERIFY
EOT
    nand_out="${BOARD_OUT_DIR}/s805-zqb2-nand-${DSM_MODEL,,}-dsm.burn.img"
    "${AMLIMG}" pack "${nand_out}" "${nand_dir}" >/dev/null
    verify_package "${nand_out}" normal
    # eMMC: bootloader + FAT boot partition
    emmc_dir="${BUILD_ROOT}/burn-zqb2-emmc"
    add_boot_partition_eMMC "${emmc_dir}" "${base}" "${BOARD_OUT_DIR}/s805-zqb2-emmc-${DSM_MODEL,,}-dsm.burn.img"
    verify_package "${BOARD_OUT_DIR}/s805-zqb2-emmc-${DSM_MODEL,,}-dsm.burn.img" sparse
    ;;
  *)
    die "pack-burn-s805: unsupported board ${BOARD_ID}"
    ;;
esac
