#!/usr/bin/env bash
# 组装引导分区：boot-root/（boot.scr + zImage(uImage) + dtb + rd.bin）→ boot.img (FAT32)
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SELF_DIR}/lib/board.sh"
# shellcheck source=common.sh
. "${SELF_DIR}/common.sh"

load_board_profile "${1:-}"

# arm64 / PVE 虚拟机：GPT + ESP(FAT32) + GRUB arm64 镜像，走单独的打包脚本
if [ "${BOOT_MODE}" = "pve" ]; then
  exec "${SELF_DIR}/pack-pve-img.sh" "$@"
fi

# 无 u-boot-tools 时退回纯 Python uImage 生成（mkuimage.py）
if ! command -v mkimage >/dev/null 2>&1; then
  need_cmd python3
fi

# 输入：内核 uImage、DTB、修补好的 rd.bin（来源优先级：BOARD_OUT_DIR > KERNEL_OUT_DIR > PATCHED_RD_BIN）
kernel_uimage="${KERNEL_UIMAGE}"
[ -f "${kernel_uimage}" ] || kernel_uimage="${BOARD_OUT_DIR}/zImage"
rd_bin="${BOARD_OUT_DIR}/rd.bin"
[ -f "${rd_bin}" ] || rd_bin="${PATCHED_RD_BIN}"
dtb_file="${KERNEL_DTB_OUT}"
[ -f "${dtb_file}" ] || dtb_file="${BOARD_OUT_DIR}/${DTB_NAME}"

[ -f "${kernel_uimage}" ] || die "missing kernel uImage: ${kernel_uimage} (先跑 ./build.sh kernel)"
[ -f "${rd_bin}" ] || die "missing rd.bin: ${rd_bin} (先跑 ./build.sh pat)"
[ -f "${dtb_file}" ] || die "missing dtb: ${dtb_file} (先跑 ./build.sh kernel)"

mkdir -p "${BOOT_ROOT}" "${BOARD_OUT_DIR}"
rm -rf "${BOOT_ROOT:?}"/*
install -m 0644 "${kernel_uimage}" "${BOOT_ROOT}/zImage"
install -m 0644 "${rd_bin}" "${BOOT_ROOT}/rd.bin"
install -m 0644 "${dtb_file}" "${BOOT_ROOT}/${DTB_NAME}"
DTB_FAT_NAME="${DTB_SFN:-MESON8B.DTB}"
install -m 0644 "${dtb_file}" "${BOOT_ROOT}/${DTB_FAT_NAME}"

# ---- boot.scr（u-boot legacy script）----------------------------------------
# FAT 8.3 短名（老 U-Boot fatload 只认 8.3）
DTB_FAT_NAME="${DTB_SFN:-MESON8B.DTB}"
bootargs="root=${ROOT_DEVICE} rw netif_num=1 syno_hw_version=${SYNO_HW_VERSION} syno_fw_version=M.115 console=${CONSOLE}"
[ -n "${EARLYCON:-}" ] && bootargs="${bootargs} earlycon=${EARLYCON}"
[ -n "${EXTRA_BOOTARGS:-}" ] && bootargs="${bootargs} ${EXTRA_BOOTARGS}"
[ -n "${SYNO_MAC1:-}" ] && bootargs="${bootargs} mac1=${SYNO_MAC1}"
[ -n "${SYNO_SN:-}" ] && bootargs="${bootargs} sn=${SYNO_SN}"

cat > "${BOOT_ROOT}/boot.cmd" <<EOF
# s805-syno-pack boot script — generated $(date -u +%Y-%m-%dT%H:%M:%SZ)
# 目标：Amlogic S805 玩客云，DSM ${DSM_MODEL}（${DSM_PLATFORM_ARCH}）${DSM_PAT_VERSION}
setenv bootargs '${bootargs}'

# 载入地址按 board profile（1GB RAM）
setenv kaddr ${KERNEL_LOAD_ADDR}
setenv raddr ${RAMDISK_LOAD_ADDR}
setenv faddr ${DTB_LOAD_ADDR}

# 引导介质：U-Boot 的 bootdev 变量（usb 0 / mmc 0 / mmc 1），由 U-Boot 在加载 boot.scr 时设置。
# OneCloud U-Boot 的 \${bootdev} 已做 Amlogic store 分区映射，fatload 直接读取 boot FAT 分区。
if fatload \${bootdev} \${kaddr} ZIMAGE; then
  echo "s805-syno: loaded ZIMAGE @ \${kaddr} from \${bootdev}"
else
  echo "s805-syno: failed to load ZIMAGE from \${bootdev}"; exit 1
fi
if fatload \${bootdev} \${raddr} RD.BIN; then
  echo "s805-syno: loaded RD.BIN @ \${raddr}"
else
  echo "s805-syno: failed to load RD.BIN from \${bootdev}"; exit 1
fi
if fatload \${bootdev} \${faddr} ${DTB_FAT_NAME}; then
  echo "s805-syno: loaded ${DTB_FAT_NAME} @ \${faddr}"
else
  echo "s805-syno: failed to load ${DTB_FAT_NAME} from \${bootdev}"; exit 1
fi

setenv bootargs "\${bootargs} fdt_addr=\${faddr}"
bootm \${kaddr} \${raddr} \${faddr}
EOF
if command -v mkimage >/dev/null 2>&1; then
  mkimage -A arm -O linux -T script -C none -n "s805-syno boot script" \
    -d "${BOOT_ROOT}/boot.cmd" "${BOOT_ROOT}/boot.scr" >/dev/null
else
  python3 "${SELF_DIR}/../tools/mkuimage.py" script "${BOOT_ROOT}/boot.cmd" "${BOOT_ROOT}/boot.scr"
fi
msg "boot.scr generated: ${BOOT_ROOT}/boot.scr"
msg "bootargs: ${bootargs}"

# ---- FAT32 boot.img ---------------------------------------------------------
boot_img="${BOOT_IMG}"
boot_mb="${BOOT_PART_SIZE_MB:-64}"
if command -v mkfs.vfat >/dev/null 2>&1 && command -v mcopy >/dev/null 2>&1; then
  rm -f "${boot_img}"
  dd if=/dev/zero of="${boot_img}" bs=1M count="${boot_mb}" status=none
  # 先 mkfs 再塞文件；卷标只保留前 11 字节
  mkfs.vfat -F 32 -n "$(printf '%-11.11s' "${BOOT_FS_LABEL}")" "${boot_img}" >/dev/null
  for f in boot.scr boot.cmd zImage rd.bin "${DTB_NAME}" "${DTB_FAT_NAME}"; do
    mcopy -i "${boot_img}" "${BOOT_ROOT}/${f}" "::/${f}"
  done
  mdir -i "${boot_img}" ::/ | tail -n +2 | head -20 >&2
  msg "boot.img (FAT32 ${boot_mb}MiB): ${boot_img}"
else
  # 纯 Python FAT32+LFN 生成（项目内置，无需 dosfstools/mtools）
  python3 "${SELF_DIR}/../tools/mkfat32.py" "${boot_img}" "${boot_mb}" "${BOOT_FS_LABEL}" \
    "boot.scr=${BOOT_ROOT}/boot.scr" "boot.cmd=${BOOT_ROOT}/boot.cmd" \
    "ZIMAGE=${BOOT_ROOT}/zImage" "RD.BIN=${BOOT_ROOT}/rd.bin" "${DTB_FAT_NAME}=${BOOT_ROOT}/${DTB_FAT_NAME}"
  msg "boot.img (FAT32 ${boot_mb}MiB, pure-python): ${boot_img}"
fi

# ---- 同步到 out -------------------------------------------------------------
mkdir -p "${BOARD_OUT_DIR}"
for f in boot.scr boot.cmd zImage rd.bin "${DTB_NAME}" "${DTB_FAT_NAME}"; do
  cp -f "${BOOT_ROOT}/${f}" "${BOARD_OUT_DIR}/${f}" 2>/dev/null || true
done
[ -f "${boot_img}" ] && cp -f "${boot_img}" "${BOARD_OUT_DIR}/boot.img"
msg "boot artifacts in ${BOARD_OUT_DIR}:"
ls -lh "${BOARD_OUT_DIR}" | sed 's/^/    /' >&2