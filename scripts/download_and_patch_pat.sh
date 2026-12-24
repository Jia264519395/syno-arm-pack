#!/usr/bin/env bash
# 下载 PAT → SynoXtract 解包 → 修补 initrd → 重打包 rd.bin（arm32: uImage；arm64: 裸 LZMA cpio）
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SELF_DIR}/lib/board.sh"
# shellcheck source=common.sh
. "${SELF_DIR}/common.sh"

load_board_profile "${1:-}"

need_cmd lzma
need_cmd cpio
[ "${INITRD_FORMAT:-uimage}" = "uimage" ] && need_cmd mkimage

mkdir -p "${MODEL_BUILD_DIR}" "${BOARD_OUT_DIR}"

pat_file="$(download_pat)"
extract_pat "${pat_file}"
patch_initrd_root "${PAT_RD_DIR}" "${PATCHED_RD_DIR}"
repack_rd

cp -f "${PATCHED_RD_BIN}" "${BOARD_OUT_DIR}/rd.bin"
cp -f "${PATCHED_RD_BIN}" "${PATCHED_UINITRD}"   # arm64: initrd 原样；GRUB 直接 initrd /boot/uInitrd
msg "initrd done: ${BOARD_OUT_DIR}/rd.bin"
msg "  original rd.bin : $(stat -c%s "${PAT_EXTRACT_DIR}/rd.bin") bytes"
msg "  patched  rd.bin : $(stat -c%s "${BOARD_OUT_DIR}/rd.bin") bytes"
sha256sum "${BOARD_OUT_DIR}/rd.bin" | awk '{print "  sha256:", $1}' >&2