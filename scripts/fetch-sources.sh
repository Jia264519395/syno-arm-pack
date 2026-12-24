#!/usr/bin/env bash
# 下载 Synology 内核源码 + 官方交叉工具链到 build/ 下（按板卡/平台区分）。
#   arm32 armada38x : linux-3.10.x-bsp.txz (≈83MB) + armada38x-gcc1220_glibc236_hard-GPL.txz (≈100MB)
#   arm64 rtd1619b : linux-5.10.x.txz      (≈120MB) + rtd1619b-gcc1220_glibc236_armv8-GPL.txz  (≈108MB)
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SELF_DIR}/lib/board.sh"
# shellcheck source=common.sh
. "${SELF_DIR}/common.sh"

load_board_profile "${1:-}"

# 板卡 conf 里显式给了就用，否则按平台回退到 armada38x 的默认地址
if [ "${DSM_PLATFORM_ARCH}" = "rtd1619b" ]; then
  : "${KERNEL_TXZ_NAME:=linux-5.10.x-rtd1619b.txz}"
  : "${TOOLCHAIN_TXZ_NAME:=rtd1619b-toolchain.txz}"
  : "${KERNEL_URL:=https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/rtd1619b/linux-5.10.x.txz}"
  : "${TOOLCHAIN_URL:=https://global.synologydownload.com/download/ToolChain/toolchain/7.4-90080/Realtek%20RTD16xxb%20Linux%205.10.55/rtd1619b-gcc1220_glibc236_armv8-GPL.txz}"
else
  : "${KERNEL_TXZ_NAME:=linux-3.10.x-bsp.txz}"
  : "${TOOLCHAIN_TXZ_NAME:=armada38x-gcc1220_glibc236_hard-GPL.txz}"
  : "${KERNEL_URL:=https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/armada38x/${KERNEL_TXZ_NAME}}"
  : "${TOOLCHAIN_URL:=https://global.synologydownload.com/download/ToolChain/toolchain/7.4-90080/Marvell%20Armada%2038x%20Linux%203.10.108/${TOOLCHAIN_TXZ_NAME}}"
fi
TC_EXTRACT_DIR="${BUILD_ROOT}/toolchain"

mkdir -p "${DOWNLOAD_DIR}" "${BUILD_ROOT}/kernel-src" "${TC_EXTRACT_DIR}" "${PROJECT_DIR}/tools/toolchain"

fetch() {
  local url="$1" dest="$2"
  if [ -s "${dest}" ]; then
    msg "already downloaded: ${dest}"
    return 0
  fi
  msg "downloading: ${url}"
  need_cmd curl
  curl -fL --retry 3 -C - -o "${dest}.part" "${url}" && mv -f "${dest}.part" "${dest}" || \
    die "download failed: ${url}"
}

if [ ! -d "${KERNEL_SRC}" ] || [ ! -f "${KERNEL_SRC}/Makefile" ]; then
  fetch "${KERNEL_URL}" "${DOWNLOAD_DIR}/${KERNEL_TXZ_NAME}"
  msg "extracting ${KERNEL_TXZ_NAME} -> ${BUILD_ROOT}/kernel-src"
  tar -xJf "${DOWNLOAD_DIR}/${KERNEL_TXZ_NAME}" -C "${BUILD_ROOT}/kernel-src" || die "extract kernel failed"
  [ -f "${KERNEL_SRC}/Makefile" ] || die "unexpected kernel tarball layout: ${KERNEL_SRC} not found"
else
  msg "kernel tree present: ${KERNEL_SRC}"
fi

tc_bin="${TC_EXTRACT_DIR}/${TOOLCHAIN_DIR_NAME}/bin"
if [ ! -x "${tc_bin}/${CROSS_COMPILE_CANDIDATES%% *}gcc" ] && \
   ! ls "${tc_bin}"/*-gcc >/dev/null 2>&1; then
  fetch "${TOOLCHAIN_URL}" "${DOWNLOAD_DIR}/${TOOLCHAIN_TXZ_NAME}"
  msg "extracting ${TOOLCHAIN_TXZ_NAME} -> ${TC_EXTRACT_DIR}"
  tar -xJf "${DOWNLOAD_DIR}/${TOOLCHAIN_TXZ_NAME}" -C "${TC_EXTRACT_DIR}" || die "extract toolchain failed"
else
  msg "toolchain present: ${tc_bin}"
fi
# 兼容旧路径 tools/toolchain/<dir>（软链，不占空间）
ln -sfn "${TC_EXTRACT_DIR}/${TOOLCHAIN_DIR_NAME}" "${PROJECT_DIR}/tools/toolchain/${TOOLCHAIN_DIR_NAME}"

msg "done. kernel=${KERNEL_SRC} toolchain=${tc_bin}"
msg "run: ./build.sh kernel ${BOARD_ID}"