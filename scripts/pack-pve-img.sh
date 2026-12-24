#!/usr/bin/env bash
# PVE arm64 的 RR 式引导镜像：
#   GPT 磁盘镜像 → 分区1 = FAT32 ESP（卷标 SYNOARM）
#     /EFI/BOOT/BOOTAA64.EFI   GRUB arm64（standalone，内嵌 grub.cfg）
#     /boot/Image              Synology linux-5.10.55 rtd1619b 内核（已开 virtio/PL011/PCI host）
#     /boot/uInitrd            修补后的 DSM initrd（rd.bin，裸 LZMA cpio）
#     /boot/grub/grub.cfg      可见的 grub 配置副本（便于改菜单）
#
# 用法：./build.sh bootimg pve-arm64    （或 ./build.sh image pve-arm64）
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SELF_DIR}/lib/board.sh"
# shellcheck source=common.sh
. "${SELF_DIR}/common.sh"

load_board_profile "${1:-}"

need_cmd grub-mkstandalone
need_cmd mkfs.vfat
need_cmd mcopy
need_cmd mmd
need_cmd sgdisk
need_cmd gzip

KERNEL_IMAGE_FILE="${KERNEL_IMAGE}"
[ -f "${KERNEL_IMAGE_FILE}" ] || KERNEL_IMAGE_FILE="${BOARD_OUT_DIR}/Image"
[ -f "${KERNEL_IMAGE_FILE}" ] || die "missing kernel Image: ${KERNEL_IMAGE} (先跑 ./build.sh kernel ${BOARD_ID})"

INITRD_FILE="${PATCHED_UINITRD}"
[ -f "${INITRD_FILE}" ] || INITRD_FILE="${PATCHED_RD_BIN}"
[ -f "${INITRD_FILE}" ] || INITRD_FILE="${BOARD_OUT_DIR}/rd.bin"
[ -f "${INITRD_FILE}" ] || die "missing initrd: ${PATCHED_RD_BIN} (先跑 ./build.sh pat ${BOARD_ID})"

# ---- GRUB arm64 模块（Debian arm64 grub-efi-arm64-bin，宿主 grub-mkstandalone 只当打包器用）----
GRUB_ARM64_DIR="${GRUB_ARM64_DIR:-${BUILD_ROOT}/pve-arm64/grub-arm64/usr/lib/grub/arm64-efi}"
GRUB_DEB_URL="${GRUB_DEB_URL:-http://deb.debian.org/debian/pool/main/g/grub2/grub-efi-arm64-bin_2.12-9+deb13u4_arm64.deb}"
if [ ! -f "${GRUB_ARM64_DIR}/linux.mod" ]; then
  msg "fetching arm64 GRUB modules: ${GRUB_DEB_URL}"
  need_cmd curl; need_cmd dpkg-deb
  deb="${BUILD_ROOT}/pve-arm64/grub-arm64.deb"
  mkdir -p "${BUILD_ROOT}/pve-arm64"
  [ -s "${deb}" ] || curl -fL --retry 3 -o "${deb}" "${GRUB_DEB_URL}" || die "failed to download arm64 grub deb"
  dpkg-deb -x "${deb}" "${BUILD_ROOT}/pve-arm64/grub-arm64"
fi
[ -f "${GRUB_ARM64_DIR}/linux.mod" ] || die "arm64 GRUB modules not found at ${GRUB_ARM64_DIR}"

# ---- bootargs（与 rk_syno_pack 的 DS423 一致 + QEMU virt 串口）-------------------
SWIOTLB="${SWIOTLB:-32768}"
COHERENT_POOL="${COHERENT_POOL:-4M}"
SYNO_FW_VERSION="${SYNO_FW_VERSION:-M.115}"
COMMON_ARGS=(
  "root=${ROOT_DEVICE}" "rw"
  "netif_num=1"
  "syno_hw_version=${SYNO_HW_VERSION}"
  "syno_fw_version=${SYNO_FW_VERSION}"
  "uio_pdrv_genirq.of_id=generic-uio"
  "vender_format_version=2" "vendor_format_version=2"
  "fw_devlink=permissive"
  "swiotlb=${SWIOTLB}"
  "coherent_pool=${COHERENT_POOL}"
  "console=${CONSOLE}"
)
[ -n "${EARLYCON:-}" ] && COMMON_ARGS+=("earlycon=${EARLYCON}")
[ -n "${EXTRA_BOOTARGS:-}" ] && COMMON_ARGS+=(${EXTRA_BOOTARGS})
[ -n "${SYNO_MAC1:-}" ] && COMMON_ARGS+=("mac1=${SYNO_MAC1}")
[ -n "${SYNO_SN:-}" ] && COMMON_ARGS+=("sn=${SYNO_SN}")
BOOTARGS="${COMMON_ARGS[*]}"
DEBUG_BOOTARGS="${BOOTARGS} loglevel=8 ignore_loglevel initcall_debug"

# ---- 组装 boot 目录树 -----------------------------------------------------------
mkdir -p "${BOOT_ROOT}" "${BOARD_OUT_DIR}"
rm -rf "${BOOT_ROOT:?}"/*
mkdir -p "${BOOT_ROOT}/boot/grub" "${BOOT_ROOT}/EFI/BOOT"
install -m 0644 "${KERNEL_IMAGE_FILE}" "${BOOT_ROOT}/boot/Image"
install -m 0644 "${INITRD_FILE}" "${BOOT_ROOT}/boot/uInitrd"

grub_cfg() {
  local args="$1"
  cat <<EOF
# syno-arm-pack — generated $(date -u +%Y-%m-%dT%H:%M:%SZ) for ${BOARD_ID}/${DSM_MODEL} (${DSM_PLATFORM_ARCH}, Linux ${DSM_KERNEL_SERIES})
set timeout=3
set default=0
insmod part_gpt
insmod fat
insmod ext2
insmod gzio
# 独立 EFI 的默认 root 是内嵌 memdisk，必须切到 ESP 分区（卷标 ${BOOT_FS_LABEL:-SYNOARM}）才能读 /boot/Image
search --no-floppy --label --set=root ${BOOT_FS_LABEL:-SYNOARM}
if test -z "\$root"; then
  set root=(hd0,gpt1)
fi
if test "\$root" = "(memdisk)"; then
  set root=(hd0,gpt1)
fi

menuentry "Synology DSM ${DSM_PAT_VERSION} (${DSM_MODEL}) — ${BOARD_ID}" {
  echo "Loading Synology DSM ${DSM_MODEL} kernel..."
  linux /boot/Image ${args}
  echo "Loading DSM initrd..."
  initrd /boot/uInitrd
  boot
}

menuentry "Synology DSM ${DSM_MODEL} — debug (loglevel=8, initcall_debug, serial)" {
  linux /boot/Image ${DEBUG_BOOTARGS}
  initrd /boot/uInitrd
  boot
}

menuentry "Reboot" { reboot }
menuentry "Power off" { halt }
EOF
}

grub_cfg "${BOOTARGS}" > "${BOOT_ROOT}/boot/grub/grub.cfg"

# ---- GRUB standalone EFI（内嵌 grub.cfg，RR 式单文件引导）------------------------
BOOTEFI="${BOOT_ROOT}/EFI/BOOT/BOOTAA64.EFI"
TMP_CFG="$(mktemp "${TMPDIR:-/tmp}/grub-cfg.XXXXXX")"
cp -f "${BOOT_ROOT}/boot/grub/grub.cfg" "${TMP_CFG}"
grub-mkstandalone -O arm64-efi \
  -d "${GRUB_ARM64_DIR}" \
  --modules="part_gpt fat ext2 gzio linux normal boot configfile search search_fs_file search_label search_fs_uuid echo test true sleep halt reboot serial terminal efi_gop all_video minicmd ls cat help" \
  -o "${BOOTEFI}" \
  "boot/grub/grub.cfg=${TMP_CFG}" 2>&1 | tail -2 || die "grub-mkstandalone failed"
rm -f "${TMP_CFG}"
[ -s "${BOOTEFI}" ] || die "grub-mkstandalone produced no output"
msg "GRUB EFI: ${BOOTEFI} ($(stat -c%s "${BOOTEFI}") bytes)"
msg "bootargs: ${BOOTARGS}"

# ---- FAT32 ESP 镜像 --------------------------------------------------------------
esp_mb="${BOOT_PART_SIZE_MB:-128}"
esp_img="${MODEL_BUILD_DIR}/esp.img"
rm -f "${esp_img}"
dd if=/dev/zero of="${esp_img}" bs=1M count="${esp_mb}" status=none
mkfs.vfat -F 32 -n "$(printf '%-11.11s' "${BOOT_FS_LABEL:-SYNOARM}")" "${esp_img}" >/dev/null
mmd -i "${esp_img}" ::/EFI ::/EFI/BOOT ::/boot ::/boot/grub
mcopy -i "${esp_img}" "${BOOTEFI}" ::/EFI/BOOT/BOOTAA64.EFI
mcopy -i "${esp_img}" "${BOOT_ROOT}/boot/Image" ::/boot/Image
mcopy -i "${esp_img}" "${BOOT_ROOT}/boot/uInitrd" ::/boot/uInitrd
mcopy -i "${esp_img}" "${BOOT_ROOT}/boot/grub/grub.cfg" ::/boot/grub/grub.cfg
mdir -i "${esp_img}" -/ ::/ | sed -n '4,20p' >&2 || true

# ---- GPT 磁盘镜像（单分区 ESP，PVE importdisk / dd 均可）----------------------------
img_mb="${PVE_IMG_SIZE_MB:-160}"
img_name="${IMG_BASENAME:-syno-arm-${BOARD_ID}-${DSM_MODEL_LOWER}.img}"
disk_img="${BOARD_OUT_DIR}/${img_name}"
rm -f "${disk_img}"
truncate -s "${img_mb}M" "${disk_img}"
sgdisk --clear \
  --set-alignment=1 \
  --new=1:2048:+"${esp_mb}M" \
  --typecode=1:EF00 \
  --change-name=1:"$(printf '%-11.11s' "${BOOT_FS_LABEL:-SYNOARM}")" \
  "${disk_img}" >/dev/null 2>&1
dd if="${esp_img}" of="${disk_img}" bs=512 seek=2048 conv=notrunc status=none
sgdisk --verify "${disk_img}" >/dev/null || die "sgdisk verify failed"
sgdisk -p "${disk_img}" >&2

# ---- 输出 -----------------------------------------------------------------------
gzip -c -n "${disk_img}" > "${disk_img}.gz"
sha256sum "${disk_img}" "${disk_img}.gz" | tee "${BOARD_OUT_DIR}/${img_name}.sha256" >&2
rm -f "${disk_img}"   # 只保留 .img.gz（解压即得）
cp -f "${BOOT_ROOT}/boot/Image" "${BOARD_OUT_DIR}/Image"
cp -f "${BOOT_ROOT}/boot/uInitrd" "${BOARD_OUT_DIR}/uInitrd"
cp -f "${BOOT_ROOT}/boot/grub/grub.cfg" "${BOARD_OUT_DIR}/grub.cfg"
msg "PVE arm64 引导镜像: ${disk_img}.gz ($(du -h "${disk_img}.gz" | awk '{print $1}'))"
msg "PVE 导入: qm importdisk <vmid> ${disk_img}.gz <storage> 或先 gzip -d"