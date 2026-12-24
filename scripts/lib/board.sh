#!/usr/bin/env bash
# 板级配置加载。由 scripts/build-main.sh source。
# 设计沿用 rk_syno_pack 的优先级：显式参数 > BOARD > SOC > build/.board > DEFAULT_BOARD_ID

board_msg() { printf '[board] %s\n' "$*" >&2; }
board_die() { printf '[board] error: %s\n' "$*" >&2; exit 1; }

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BOARD_CONF_DIR="${PROJECT_DIR}/boards"
BUILD_ROOT="${BUILD_ROOT:-${PROJECT_DIR}/build}"
OUTPUT_ROOT="${PROJECT_ROOT_OUT:-${BUILD_ROOT}/out}"
SELECTED_BOARD_FILE="${BUILD_ROOT}/.board"
DEFAULT_BOARD_ID="s805-onecloud"

normalize_dsm_model() {
  local model="${1:-}"
  model="$(printf '%s' "${model}" | tr '[:lower:]' '[:upper:]')"
  case "${model}" in
    DS116|DS216J|DS216|DS416J|DS416SLIM|DS218J|DS419SLIM|RS217|RS816)
      printf '%s\n' "${model}" ;;
    "") printf '%s\n' "DS116" ;;
    *) board_die "unsupported armada38x model: ${model} (supported: DS116 DS216J DS216 DS416J DS416SLIM DS218J DS419SLIM RS217 RS816)" ;;
  esac
}

# 把模型映射到 armada38x 家族里的对外机型名（DS116 保留自己）
dsm_pat_model() {
  local model="${1:-DS116}"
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
  local conf id soc desc
  for conf in "${BOARD_CONF_DIR}"/*.conf; do
    [ -f "${conf}" ] || continue
    id="$(sed -n 's/^BOARD_ID="\(.*\)"/\1/p' "${conf}" | head -1)"
    soc="$(sed -n 's/^SOC="\(.*\)"/\1/p' "${conf}" | head -1)"
    desc="$(sed -n 's/^BOARD_DESC="\(.*\)"/\1/p' "${conf}" | head -1)"
    printf '%-22s soc=%-8s %s\n' "${id}" "${soc}" "${desc}"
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
#   2) tools/toolchain/<TOOLCHAIN_DIR_NAME>/bin/<候选前缀>gcc
#   3) 系统 PATH 里的 arm-linux-gnueabihf- 等
detect_cross_compile() {
  local tc_root="${TOOLCHAIN_ROOT:-${PROJECT_DIR}/tools/toolchain}"
  local prefix gcc

  for prefix in ${CROSS_COMPILE_CANDIDATES:-arm-unknown-linux-gnueabi- arm-linux-gnueabihf-}; do
    for gcc in \
      "${tc_root}/${TOOLCHAIN_DIR_NAME}/bin/${prefix}gcc" \
      "${tc_root}/${TOOLCHAIN_DIR_NAME}/bin/"*"-gcc" \
      "${PROJECT_DIR}/tools/prebuilts/"*"/bin/${prefix}gcc"
    do
      [ -x "${gcc}" ] || continue
      printf '%s\n' "${gcc%gcc}"
      return 0
    done
  done

  for prefix in ${CROSS_COMPILE_CANDIDATES:-arm-unknown-linux-gnueabi- arm-linux-gnueabihf-}; do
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
    board_die "no ARM 32-bit toolchain found; set CROSS_COMPILE or put Synology armada38x toolchain under tools/toolchain/${TOOLCHAIN_DIR_NAME}"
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

  DSM_MODEL="$(normalize_dsm_model "${_ovr_dsm_model:-${DEFAULT_DSM_MODEL:-DS116}}")"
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

  TOOLCHAIN_ROOT="${TOOLCHAIN_ROOT:-${PROJECT_DIR}/tools/toolchain}"
  BOARD_BUILD_DIR="${BUILD_ROOT}/${BOARD_ID}"
  MODEL_BUILD_DIR="${BOARD_BUILD_DIR}/${DSM_MODEL_LOWER}"
  BOARD_OUT_DIR="${OUTPUT_ROOT}/${BOARD_ID}/${DSM_MODEL_LOWER}"
  DOWNLOAD_DIR="${DOWNLOAD_DIR:-${BUILD_ROOT}/downloads}"

  KERNEL_SRC="${_ovr_kernel_src:-${KERNEL_SRC:-${BUILD_ROOT}/kernel-src/${KERNEL_SRC_DIR_NAME}}}"
  KERNEL_BUILD="${KERNEL_BUILD:-${KERNEL_SRC}}"
  KERNEL_OUT_DIR="${KERNEL_OUT_DIR:-${MODEL_BUILD_DIR}/kernel-out}"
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
  export KERNEL_ARCH KERNEL_SRC KERNEL_BUILD KERNEL_OUT_DIR KERNEL_UIMAGE KERNEL_DTB_OUT KERNEL_DEFCONFIG DTB_NAME SYNO_HDDMON_KO
  export CROSS_COMPILE TOOLCHAIN_ROOT
  export CONSOLE EARLYCON EXTRA_BOOTARGS ROOT_DEVICE
  export KERNEL_LOAD_ADDR KERNEL_ENTRY_ADDR DTB_LOAD_ADDR RAMDISK_LOAD_ADDR
  export SATA_SLOT_MODE SYNO_MAX_DISKS SYNO_INTERNAL_PORTCFG SYNO_USB_PORTCFG ENABLE_BOOTANIM
  export BOOT_PART_SIZE_MB BOOT_FS_LABEL BOOT_FS_TYPE BOOT_ROOT BOOT_IMG
  export DSM_PAT_VERSION
  export BOARD_BUILD_DIR MODEL_BUILD_DIR BOARD_OUT_DIR DOWNLOAD_DIR
  export PAT_EXTRACT_DIR PAT_RD_DIR PATCHED_RD_DIR PATCHED_RD_BIN PATCHED_UINITRD
  export PATCH_ROOT_DIR JOBS
}