#!/usr/bin/env bash
# 下载 Synology armada38x (Linux 3.10.108) 内核源码 + 官方交叉工具链，解压到 build/ 下。
#   内核：Synology NAS GPL Source 7.4-90080/armada38x/linux-3.10.x-bsp.txz   (≈83MB)
#   工具链：ToolChain 7.4-90080/Marvell Armada 38x Linux 3.10.108/armada38x-gcc1220_glibc236_hard-GPL.txz (≈100MB)
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SELF_DIR}/lib/board.sh"
# shellcheck source=common.sh
. "${SELF_DIR}/common.sh"

load_board_profile "${1:-}"

KERNEL_TXZ_NAME="linux-3.10.x-bsp.txz"
TOOLCHAIN_TXZ_NAME="armada38x-gcc1220_glibc236_hard-GPL.txz"

KERNEL_URL="${KERNEL_URL:-https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/armada38x/${KERNEL_TXZ_NAME}}"
TOOLCHAIN_URL="${TOOLCHAIN_URL:-https://global.synologydownload.com/download/ToolChain/toolchain/7.4-90080/Marvell%20Armada%2038x%20Linux%203.10.108/${TOOLCHAIN_TXZ_NAME}}"

mkdir -p "${DOWNLOAD_DIR}" "${BUILD_ROOT}/kernel-src" "${TOOLCHAIN_ROOT}"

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

tc_bin="${TOOLCHAIN_ROOT}/${TOOLCHAIN_DIR_NAME}/bin"
if [ ! -x "${tc_bin}/${CROSS_COMPILE_CANDIDATES%% *}gcc" ] && \
   ! ls "${tc_bin}"/*-gcc >/dev/null 2>&1; then
  fetch "${TOOLCHAIN_URL}" "${DOWNLOAD_DIR}/${TOOLCHAIN_TXZ_NAME}"
  msg "extracting ${TOOLCHAIN_TXZ_NAME} -> ${TOOLCHAIN_ROOT}"
  tar -xJf "${DOWNLOAD_DIR}/${TOOLCHAIN_TXZ_NAME}" -C "${TOOLCHAIN_ROOT}" || die "extract toolchain failed"
else
  msg "toolchain present: ${tc_bin}"
fi

msg "done. kernel=${KERNEL_SRC} toolchain=${TOOLCHAIN_ROOT}/${TOOLCHAIN_DIR_NAME}/bin"
msg "run: ./build.sh kernel"