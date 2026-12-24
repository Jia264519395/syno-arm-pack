#!/usr/bin/env bash
# 板级配置加载（syno-arm-pack：arm32 + arm64 统一）。
# 设计沿用 rk_syno_pack 的优先级：显式参数 > BOARD > SOC > build/.board > DEFAULT_BOARD_ID
#
# 板级配置分两类：
#   arm32（Amlogic S805 盒子）：KERNEL_ARCH=arm  DSM_PLATFORM=armada38x  BOOT_MODE=uboot
#   arm64（PVE 虚拟机 / virt）：KERNEL_ARCH=arm64 DSM_PLATFORM=rtd1619b  BOOT_MODE=pve

board_msg() { printf '[board] %s\n' "$*" >&2; }
board_die() { printf '[board] error: %s\n' "$*" >&2; exit 1; }

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BOARD_CONF_DIR="${PROJECT_DIR}/boards"
BUILD_ROOT="${BUILD_ROOT:-${PROJECT_DIR}/build}"
OUTPUT_ROOT="${PROJECT_ROOT_OUT:-${BUILD_ROOT}/out}"
SELECTED_BOARD_FILE="${BUILD_ROOT}/.board"
DEFAULT_BOARD_ID="pve-arm64"

# 把模型映射到平台白名单（大小写不敏感）
normalize_dsm_model() {
  local platform="${1:-}"
  local model="${2:-}"
  model="$(printf '%s' "${model}" | tr '[:lower:]' '[:upper:]')"
  case "${platform}" in
    armada38x)
      case "${model}" in
        DS116|DS216J|DS216|DS416J|DS416SLIM|DS218J|DS419SLIM|RS217|RS816|"") printf '%s\n' "${model:-DS116}" ;;
        *) board_die "unsupported armada38x model: ${model} (supported: DS116 DS216J DS216 DS416J DS416SLIM DS218J DS419SLIM RS217 RS816)" ;;
      esac
      ;;
    rtd1619b)
      case "${model}" in
        DS423|DS124|DS223|DS223J|"") printf '%s\n' "${model:-DS423}" ;;
        *) board_die "unsupported rtd1619b model: ${model} (supported: DS423 DS124 DS223 DS223J)" ;;
      esac
      ;;
    *)
      printf '%s\n' "${model}"
      ;;
  esac
}

# 把模型映射到 PAT 文件名里的大小写
dsm_pat_model() {
  local model="${1:-DS423}"
  printf '%s\n' "${model}" | tr '[:upper:]' '[:lower:]'
}

find_board_conf() {
  local query="$1" conf
  for conf in "${BOARD_CONF_DIR}"/*.conf; do
    [ -f "${conf}" ] || continue
    local id aliases soc family
    id="$(sed -n 's/^BOARD_ID="\(.*\)"/\1/p' "${conf}" | head -1)"
    aliases="$(sed -n 's/^BOARD_ALIASES="\(.*\)"/\1/p' "${conf}" | head -1)"
    soc="$(sed -n 's/^SOC="\(.*\)"/\1/p' "${conf}" | head -1)"
    family="$(sed -n 's/^SOC_FAMILY="\(.*\)"/\1/p' "${conf}" | head -1)"
    case " ${id} ${aliases} ${soc} ${family} " in
      *" ${query} "*) printf '%s\n' "${conf}"; return 0 ;;
    esac
    if [ "${query}" = "$(basename "${conf}" .conf)" ]; then
      printf '%s\n' "${conf}"; return 0
    fi
  done
  return 1
}

list_boards() {
  local conf id soc arch desc
  for conf in "${BOARD_CONF_DIR}"/*.conf; do
    [ -f "${conf}" ] || continue
    id="$(sed -n 's/^BOARD_ID="\(.*\)"/\1/p' "${conf}" | head -1)"
    soc="$(sed -n 's/^SOC="\(.*\)"/\1/p' "${conf}" | head -1)"
    arch="$(sed -n 's/^KERNEL_ARCH="\(.*\)"/\1/p' "${conf}" | head -1)"
    desc="$(sed -n 's/^BOARD_DESC="\(.*\)"/\1/p' "${conf}" | head -1)"
    printf '%-22s arch=%-5s soc=%-8s %s\n' "${id}" "${arch}" "${soc}" "${desc}"
  done
}

set_default_board() {
  local query="${1:-}"
  local conf id
  conf="$(find_board_conf "${query}")" || board_die "unknown board or SOC: ${query} (run './build.sh boards' to list)"
  id="$( (source "${conf}" && printf '%s' "${BOARD_ID}") )"
  mkdir -p "${BUILD_ROOT}"
  printf '%s\n' "${id}" > "${SELECTED_BOARD_FILE}"
  board_msg "selected default board: ${id}"
}

# 工具链探测顺序：
#   1) 显式 CROSS_COMPILE（环境变量 / 命令行）
#   2) tools/toolchain/<TOOLCHAIN_DIR_NAME>/bin/<候选前缀>gcc（fetch 会解压到 build/toolchain 并软链到 tools/toolchain）
#   3) build/toolchain/<TOOLCHAIN_DIR_NAME>/bin/...
#   4) 系统 PATH 里的候选前缀
detect_cross_compile() {
  local tc_root="${TOOLCHAIN_ROOT:-${PROJECT_DIR}/tools/toolchain}"
  local prefix gcc dirs=("${tc_root}" "${BUILD_ROOT}/toolchain")

  for prefix in ${CROSS_COMPILE_CANDIDATES:-}; do
    for dir in "${dirs[@]}"; do
      for gcc in \
        "${dir}/${TOOLCHAIN_DIR_NAME}/bin/${prefix}gcc" \
        "${dir}/${TOOLCHAIN_DIR_NAME}/bin/"*"-gcc"
      do
        [ -x "${gcc}" ] || continue
        printf '%s\n' "${gcc%gcc}"
        return 0
      done
    done
  done

  for prefix in ${CROSS_COMPILE_CANDIDATES:-}; do
    if command -v "${prefix}gcc" >/dev/null 2>&1; then
      printf '%s\n' "${prefix}"
      return 0
    fi
  done

  return 1
}

ensure_cross_compile() {
  if [ -n "${CROSS_COMPILE:-}" ] && command -v "${CROSS_COMPILE}gcc" >/dev/null 2>&1; then
    export CROSS_COMPILE
    return 0
  fi
  CROSS_COMPILE="$(detect_cross_compile)" || \
    board_die "no ${KERNEL_ARCH} toolchain found; run './build.sh fetch ${BOARD_ID}' or set CROSS_COMPILE (expected ${CROSS_COMPILE_CANDIDATES:-?})"
  export CROSS_COMPILE
}

load_board_profile() {
  local requested="${1:-}"
  local query="" conf

  local _ovr_dsm_model="${DSM_MODEL:-${SYNO_HW_VERSION:-}}"
  local _ovr_root_device="${ROOT_DEVICE:-}"
  local _ovr_kernel_defconfig="${KERNEL_DEFCONFIG:-}"
  local _ovr_dtb_name="${DTB_NAME:-}"
  local _ovr_console="${CONSOLE:-}"
  local _ovr_earlycon="${EARLYCON:-}"
  local _ovr_extra_bootargs="${EXTRA_BOOTARGS:-}"
  local _ovr_max_disks="${SYNO_MAX_DISKS:-}"
  local _ovr_enable_bootanim="${ENABLE_BOOTANIM:-}"
  local _ovr_kernel_src="${KERNEL_SRC:-}"
  local _ovr_boot_part_size="${BOOT_PART_SIZE_MB:-}"
  local _ovr_pat_version="${DSM_PAT_VERSION:-}"
  local _ovr_cross_compile="${CROSS_COMPILE:-}"

  if [ -n "${requested}" ]; then
    query="${requested}"
  elif [ -n "${BOARD:-}" ]; then
    query="${BOARD}"
  elif [ -n "${SOC:-}" ]; then
    query="${SOC}"
  elif [ -r "${SELECTED_BOARD_FILE}" ]; then
    read -r query < "${SELECTED_BOARD_FILE}" || true
  fi
  query="${query:-${DEFAULT_BOARD_ID}}"

  conf="$(find_board_conf "${query}")" || \
    board_die "unknown board or SOC: ${query} (run './build.sh boards' to list)"
  # shellcheck disable=SC1090
  source "${conf}"
  BOARD_CONF="${conf}"

  DSM_MODEL="$(normalize_dsm_model "${DSM_PLATFORM_ARCH}" "${_ovr_dsm_model:-${DEFAULT_DSM_MODEL:-DS423}}")"
  DSM_MODEL_LOWER="$(printf '%s' "${DSM_MODEL}" | tr '[:upper:]' '[:lower:]')"
  SYNO_HW_VERSION="${DSM_MODEL}"
  PAT_MODEL="$(dsm_pat_model "${DSM_MODEL}")"

  [ -n "${_ovr_root_device}" ] && ROOT_DEVICE="${_ovr_root_device}"
  ROOT_DEVICE="${ROOT_DEVICE:-/dev/md0}"

  [ -n "${_ovr_kernel_defconfig}" ] && KERNEL_DEFCONFIG="${_ovr_kernel_defconfig}"
  [ -n "${_ovr_dtb_name}" ] && DTB_NAME="${_ovr_dtb_name}"
  [ -n "${_ovr_console}" ] && CONSOLE="${_ovr_console}"
  [ -n "${_ovr_earlycon}" ] && EARLYCON="${_ovr_earlycon}"
  [ -n "${_ovr_extra_bootargs}" ] && EXTRA_BOOTARGS="${_ovr_extra_bootargs}"
  [ -n "${_ovr_max_disks}" ] && SYNO_MAX_DISKS="${_ovr_max_disks}"
  [ -n "${_ovr_enable_bootanim}" ] && ENABLE_BOOTANIM="${_ovr_enable_bootanim}"
  [ -n "${_ovr_boot_part_size}" ] && BOOT_PART_SIZE_MB="${_ovr_boot_part_size}"
  [ -n "${_ovr_pat_version}" ] && DSM_PAT_VERSION="${_ovr_pat_version}"
  [ -n "${_ovr_cross_compile}" ] && CROSS_COMPILE="${_ovr_cross_compile}"
  DSM_PAT_VERSION="${DSM_PAT_VERSION:-${DEFAULT_DSM_PAT_VERSION:-7.4.1}}"

  # ---- 架构相关默认值 -------------------------------------------------------
  KERNEL_ARCH="${KERNEL_ARCH:-arm}"
  case "${KERNEL_ARCH}" in
    arm)
      : "${KERNEL_TARGET:=zImage}"
      : "${KERNEL_IMAGE_REL:=arch/arm/boot/zImage}"
      : "${INITRD_FORMAT:=uimage}"
      : "${BOOT_MODE:=uboot}"
      : "${INITRD_PATCH_SCRIPT:=patches/0000-s805-initrd-fixes.sh}"
      ;;
    arm64)
      : "${KERNEL_TARGET:=Image}"
      : "${KERNEL_IMAGE_REL:=arch/arm64/boot/Image}"
      : "${INITRD_FORMAT:=lzma-cpio}"
      : "${BOOT_MODE:=pve}"
      : "${INITRD_PATCH_SCRIPT:=patches/0000-pve-initrd-fixes.sh}"
      ;;
    *) board_die "unsupported KERNEL_ARCH: ${KERNEL_ARCH}" ;;
  esac
  : "${DTB_NAME:=}"
  : "${SYNO_FW_VERSION:=M.115}"
  : "${SWIOTLB:=32768}"
  : "${COHERENT_POOL:=4M}"
  : "${ENABLE_BOOTANIM:=0}"

  TOOLCHAIN_ROOT="${TOOLCHAIN_ROOT:-${PROJECT_DIR}/tools/toolchain}"
  BOARD_BUILD_DIR="${BUILD_ROOT}/${BOARD_ID}"
  # 内核源码按架构共享（arm32 的 3.10.108 与 arm64 的 5.10.55 各自一份）
  SHARED_KERNEL_SRC="${BUILD_ROOT}/kernel-src/${KERNEL_SRC_DIR_NAME}"
  MODEL_BUILD_DIR="${BOARD_BUILD_DIR}/${DSM_MODEL_LOWER}"
  BOARD_OUT_DIR="${OUTPUT_ROOT}/${BOARD_ID}/${DSM_MODEL_LOWER}"
  DOWNLOAD_DIR="${DOWNLOAD_DIR:-${BUILD_ROOT}/downloads}"

  KERNEL_SRC="${_ovr_kernel_src:-${KERNEL_SRC:-${SHARED_KERNEL_SRC}}}"
  KERNEL_BUILD="${KERNEL_BUILD:-${KERNEL_SRC}}"
  KERNEL_OUT_DIR="${KERNEL_OUT_DIR:-${MODEL_BUILD_DIR}/kernel-out}"
  KERNEL_IMAGE="${KERNEL_OUT_DIR}/${KERNEL_TARGET}"
  KERNEL_UIMAGE="${KERNEL_OUT_DIR}/zImage.uImage"
  KERNEL_DTB_OUT="${KERNEL_OUT_DIR}/${DTB_NAME}"
  SYNO_HDDMON_KO="${KERNEL_OUT_DIR}/modules/syno_hddmon.ko"

  PAT_EXTRACT_DIR="${PAT_EXTRACT_DIR:-${MODEL_BUILD_DIR}/pat-extract}"
  PAT_RD_DIR="${PAT_RD_DIR:-${MODEL_BUILD_DIR}/pat-rd}"
  PATCHED_RD_DIR="${PATCHED_RD_DIR:-${MODEL_BUILD_DIR}/pat-rd-patched}"
  PATCHED_RD_BIN="${PATCHED_RD_BIN:-${MODEL_BUILD_DIR}/rd.bin}"
  PATCHED_UINITRD="${PATCHED_UINITRD:-${MODEL_BUILD_DIR}/uInitrd}"

  BOOT_ROOT="${BOOT_ROOT:-${MODEL_BUILD_DIR}/boot-root}"
  BOOT_IMG="${BOOT_IMG:-${MODEL_BUILD_DIR}/boot.img}"
  PATCH_ROOT_DIR="${PROJECT_DIR}/patches"
  JOBS="${JOBS:-$(nproc)}"

  export BOARD="${BOARD_ID}" BOARD_ID SOC SOC_FAMILY BOARD_CONF
  export DSM_MODEL DSM_MODEL_LOWER SYNO_HW_VERSION PAT_MODEL
  export DSM_PLATFORM_ARCH DSM_PLATFORM_NAME DSM_KERNEL_SERIES
  export KERNEL_ARCH KERNEL_SRC KERNEL_BUILD KERNEL_OUT_DIR KERNEL_IMAGE KERNEL_IMAGE_REL KERNEL_TARGET KERNEL_UIMAGE KERNEL_DTB_OUT KERNEL_DEFCONFIG DTB_NAME SYNO_HDDMON_KO
  export CROSS_COMPILE TOOLCHAIN_ROOT
  export CONSOLE EARLYCON EXTRA_BOOTARGS ROOT_DEVICE SYNO_FW_VERSION SWIOTLB COHERENT_POOL
  export KERNEL_LOAD_ADDR KERNEL_ENTRY_ADDR DTB_LOAD_ADDR RAMDISK_LOAD_ADDR
  export SATA_SLOT_MODE SYNO_MAX_DISKS SYNO_INTERNAL_PORTCFG SYNO_USB_PORTCFG ENABLE_BOOTANIM
  export INITRD_FORMAT BOOT_MODE INITRD_PATCH_SCRIPT
  export BOOT_PART_SIZE_MB BOOT_FS_LABEL BOOT_FS_TYPE BOOT_ROOT BOOT_IMG
  export DSM_PAT_VERSION
  export BOARD_BUILD_DIR MODEL_BUILD_DIR BOARD_OUT_DIR DOWNLOAD_DIR
  export PAT_EXTRACT_DIR PAT_RD_DIR PATCHED_RD_DIR PATCHED_RD_BIN PATCHED_UINITRD
  export PATCH_ROOT_DIR JOBS
}