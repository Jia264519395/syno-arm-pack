#!/usr/bin/env bash
# syno-arm-pack 构建入口（arm32 + arm64 统一）
# 用法：./build.sh <command> [board] [args]
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SELF_DIR}/lib/board.sh"
# shellcheck source=../common.sh
. "${SELF_DIR}/common.sh"

usage() {
  cat <<'USAGE'
syno-arm-pack — 群晖 DSM 的 ARM 引导/移植工程（RR 式引导镜像）：arm64 PVE 虚拟机 + arm32 S805 盒子

用法: ./build.sh <command> [board] [args]
      （board 省略时用 build/.board 里 select 的默认板卡，都没有则用 pve-arm64）

板卡/环境:
  boards                     列出可用板卡（arch=arm64 / arm32）
  select <board|soc>         设置默认板卡（pve / pve-arm64 / s805 / s805-onecloud / s805-zqb2 ...）
  status [board]             打印当前生效的板卡/路径/版本

构建:
  fetch [board]              下载 Synology 内核源码 + 官方交叉工具链到 build/ 下
  pat   [board]              下载 PAT → SynoXtract 解包 → 修补 initrd → 产出 rd.bin
  patch-initrd [board] [rd]  直接修补已有 rd.bin（跳过 PAT 下载）
  kernel [board]             编译内核 → Image/zImage + 模块（arm64: Image；arm32: zImage+uImage+dtb）
  bootimg [board]            组装引导镜像：
                               arm64/pve : GPT + FAT32 ESP + GRUB arm64 → syno-arm-pve-arm64-<model>.img.gz
                               arm32/uboot: boot.scr + zImage + dtb + rd.bin → boot.img(FAT32)
  image [board]              同 bootimg（别名）
  burn  [board]              S805 专用：打包 Amlogic USB Burning Tool 线刷包（.burn.img）
  all   [board]              pat → kernel → bootimg

清理:
  clean                      删除当前板卡构建目录 build/<board>
  clean-all                  删除整个 build/

常用环境变量（覆盖 boards/*.conf 默认值）:
  DSM_MODEL=DS423|DS124      目标 DS 机型
  DSM_PAT_VERSION=7.4.1      PAT 版本（7.4.1 / 7.4 / 7.2.2 / 7.1.1）
  CROSS_COMPILE=...          交叉工具链前缀
  KERNEL_SRC=...             内核源码目录
  SYNO_MAX_DISKS=4           synoinfo maxdisks（留空 = 保持 PAT 默认）
  SYNO_MAC1 / SYNO_SN        固定 MAC / SN（写进内核命令行）
  JOBS=$(nproc)              并行编译数
USAGE
}

cmd="${1:-help}"
[ $# -gt 0 ] && shift || true

case "${cmd}" in
  boards)
    list_boards
    ;;
  select)
    [ $# -ge 1 ] || die "usage: ./build.sh select <board|soc>"
    set_default_board "$1"
    ;;
  status)
    load_board_profile "${1:-}"
    cat <<EOI
BOARD_ID            = ${BOARD_ID}
SOC                 = ${SOC} (${SOC_FAMILY}, ARCH=${KERNEL_ARCH})
BOARD_DESC          = ${BOARD_DESC}
DSM_MODEL           = ${DSM_MODEL}  (unique=synology_${DSM_PLATFORM_ARCH}_${PAT_MODEL})
DSM_PAT_VERSION     = ${DSM_PAT_VERSION}  (build $(pat_build_for_version "${DSM_PAT_VERSION}"))
PAT_URL             = $(pat_url)
DSM_KERNEL_SERIES   = ${DSM_KERNEL_SERIES}
KERNEL_SRC          = ${KERNEL_SRC}
KERNEL_DEFCONFIG    = ${KERNEL_DEFCONFIG}
KERNEL_TARGET       = ${KERNEL_TARGET}
DTB_NAME            = ${DTB_NAME:-<none>}
INITRD_FORMAT       = ${INITRD_FORMAT}
BOOT_MODE           = ${BOOT_MODE}
CROSS_COMPILE       = ${CROSS_COMPILE:-<auto>}
BUILD_DIR           = ${BOARD_BUILD_DIR}
OUT_DIR             = ${BOARD_OUT_DIR}
BOOT_PART           = ${BOOT_PART_SIZE_MB}MiB ${BOOT_FS_TYPE} label=${BOOT_FS_LABEL}
CONSOLE             = ${CONSOLE}
EOI
    ;;
  fetch)
    load_board_profile "${1:-}"
    exec "${SELF_DIR}/fetch-sources.sh" "${1:-}"
    ;;
  pat)
    load_board_profile "${1:-}"
    exec "${SELF_DIR}/download_and_patch_pat.sh" "${1:-}"
    ;;
  patch-initrd)
    load_board_profile "${1:-}"
    shift || true
    exec "${SELF_DIR}/patch-initrd-file.sh" "$@"
    ;;
  kernel)
    load_board_profile "${1:-}"
    exec "${SELF_DIR}/build-kernel.sh" "${1:-}"
    ;;
  bootimg|image)
    load_board_profile "${1:-}"
    exec "${SELF_DIR}/pack-boot.sh" "${1:-}"
    ;;
  burn)
    load_board_profile "${1:-}"
    exec "${SELF_DIR}/pack-burn-s805.sh" "${1:-}"
    ;;
  all)
    load_board_profile "${1:-}"
    "${SELF_DIR}/download_and_patch_pat.sh" "${1:-}"
    "${SELF_DIR}/build-kernel.sh" "${1:-}"
    "${SELF_DIR}/pack-boot.sh" "${1:-}"
    ;;
  clean)
    load_board_profile "${1:-}"
    msg "removing ${BOARD_BUILD_DIR}"
    rm -rf "${BOARD_BUILD_DIR}"
    ;;
  clean-all)
    msg "removing ${BUILD_ROOT}"
    rm -rf "${BUILD_ROOT}"
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    usage
    die "unknown command: ${cmd}"
    ;;
esac
