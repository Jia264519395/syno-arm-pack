#!/usr/bin/env bash
# s805-syno-pack 构建入口
# 用法：./build.sh <command> [args]
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SELF_DIR}/lib/board.sh"
# shellcheck source=../common.sh
. "${SELF_DIR}/common.sh"

usage() {
  cat <<'EOF'
s805-syno-pack — 群晖 DSM 7.4 (armada38x/DS116) for Amlogic S805 玩客云

用法: ./build.sh <command> [opts]

板卡/环境:
  boards                     列出可用板卡配置
  select <board|soc>         设置默认板卡（s805 / onecloud / s805-onecloud）
  status                     打印当前生效的板卡/路径/版本
  fetch                      下载 Synology armada38x 内核源码 + 工具链（到 build/ 下）

构建:
  pat                        下载 PAT → SynoXtract 解包 → 修补 initrd → 产出 rd.bin(uImage)
  patch-initrd [rd.bin]      直接修补已有 rd.bin（默认用 PAT_EXTRACT_DIR/rd.bin）
  kernel                     编译 Synology 3.10.108 meson8b 内核 → zImage.uImage + dtb + 模块
  bootimg                    组装引导分区 boot-root/ → boot.scr + boot.img(FAT32)
  all                        pat → kernel → bootimg

清理:
  clean                      删除当前板卡构建目录 build/<board>
  clean-all                  删除整个 build/

常用环境变量（覆盖 boards/*.conf 默认值）:
  DSM_MODEL=DS116            目标 DS 机型（armada38x 家族）
  DSM_PAT_VERSION=7.4.1      PAT 版本（7.4.1 / 7.4 / 7.2.2 / 7.1.1）
  CROSS_COMPILE=...          ARM32 工具链前缀
  KERNEL_SRC=...             linux-3.10.x-bsp 源码目录
  SYNO_MAX_DISKS=1           synoinfo maxdisks
  JOBS=$(nproc)              并行编译数
EOF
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
    cat <<EOF
BOARD_ID            = ${BOARD_ID}
SOC                 = ${SOC} (${SOC_FAMILY}, ARCH=${KERNEL_ARCH})
DSM_MODEL           = ${DSM_MODEL}  (unique=synology_${DSM_PLATFORM_ARCH}_${PAT_MODEL})
DSM_PAT_VERSION     = ${DSM_PAT_VERSION}  (build $(pat_build_for_version "${DSM_PAT_VERSION}"))
PAT_URL             = $(pat_url)
KERNEL_SRC          = ${KERNEL_SRC}
KERNEL_DEFCONFIG    = ${KERNEL_DEFCONFIG}
DTB_NAME            = ${DTB_NAME}
CROSS_COMPILE       = ${CROSS_COMPILE:-<auto>}
BUILD_DIR           = ${BOARD_BUILD_DIR}
OUT_DIR             = ${BOARD_OUT_DIR}
BOOT_PART           = ${BOOT_PART_SIZE_MB}MiB ${BOOT_FS_TYPE} label=${BOOT_FS_LABEL}
CONSOLE             = ${CONSOLE}
EOF
    ;;
  fetch)
    load_board_profile "${1:-}"
    exec "${SELF_DIR}/fetch-sources.sh"
    ;;
  pat)
    load_board_profile "${1:-}"
    exec "${SELF_DIR}/download_and_patch_pat.sh"
    ;;
  patch-initrd)
    load_board_profile "${1:-}"
    shift || true
    exec "${SELF_DIR}/patch-initrd-file.sh" "$@"
    ;;
  kernel)
    load_board_profile "${1:-}"
    exec "${SELF_DIR}/build-kernel.sh"
    ;;
  bootimg)
    load_board_profile "${1:-}"
    exec "${SELF_DIR}/pack-boot.sh"
    ;;
  all)
    load_board_profile "${1:-}"
    "${SELF_DIR}/download_and_patch_pat.sh"
    "${SELF_DIR}/build-kernel.sh"
    "${SELF_DIR}/pack-boot.sh"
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