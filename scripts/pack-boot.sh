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

need_cmd mkimage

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

# ---- boot.scr（u-boot legacy script）----------------------------------------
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

# 引导介质：第一个 MMC 设备第 1 分区（FAT32，卷标 ${BOOT_FS_LABEL}）
# 若从 USB 盘引导改成 usb:1，从 SD 改成 mmc 1:1
if load mmc 0:1 \${kaddr} zImage; then
  echo "s805-syno: loaded zImage @ \${kaddr}"
else
  echo "s805-syno: failed to load zImage from mmc 0:1"; exit 1
fi
if load mmc 0:1 \${raddr} rd.bin; then
  echo "s805-syno: loaded rd.bin @ \${raddr}"
else
  echo "s805-syno: failed to load rd.bin from mmc 0:1"; exit 1
fi
if load mmc 0:1 \${faddr} ${DTB_NAME}; then
  echo "s805-syno: loaded ${DTB_NAME} @ \${faddr}"
else
  echo "s805-syno: failed to load ${DTB_NAME} from mmc 0:1"; exit 1
fi

setenv bootargs "\${bootargs} fdt_addr=\${faddr}"
bootm \${kaddr} \${raddr} \${faddr}
EOF
mkimage -A arm -O linux -T script -C none -n "s805-syno boot script" \
  -d "${BOOT_ROOT}/boot.cmd" "${BOOT_ROOT}/boot.scr" >/dev/null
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
  for f in boot.scr boot.cmd zImage rd.bin "${DTB_NAME}"; do
    mcopy -i "${boot_img}" "${BOOT_ROOT}/${f}" "::/${f}"
  done
  mdir -i "${boot_img}" ::/ | tail -n +2 | head -20 >&2
  msg "boot.img (FAT32 ${boot_mb}MiB): ${boot_img}"
else
  warn "mkfs.vfat/mcopy 不可用（apt install dosfstools mtools），跳过 boot.img，仅保留 ${BOOT_ROOT}/"
fi

# ---- 同步到 out -------------------------------------------------------------
mkdir -p "${BOARD_OUT_DIR}"
for f in boot.scr boot.cmd zImage rd.bin "${DTB_NAME}"; do
  cp -f "${BOOT_ROOT}/${f}" "${BOARD_OUT_DIR}/${f}" 2>/dev/null || true
done
[ -f "${boot_img}" ] && cp -f "${boot_img}" "${BOARD_OUT_DIR}/boot.img"
msg "boot artifacts in ${BOARD_OUT_DIR}:"
ls -lh "${BOARD_OUT_DIR}" | sed 's/^/    /' >&2