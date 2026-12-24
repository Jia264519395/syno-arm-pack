#!/usr/bin/env bash
# 直接修补已有 rd.bin（跳过 PAT 下载）：./build.sh patch-initrd [path/to/rd.bin]
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SELF_DIR}/lib/board.sh"
# shellcheck source=common.sh
. "${SELF_DIR}/common.sh"

load_board_profile "${1:-}"
rd_file="${1:-${PAT_EXTRACT_DIR}/rd.bin}"

need_file "${rd_file}" "请先跑 ./build.sh pat 或显式传入 rd.bin 路径"

msg "repatching initrd from: ${rd_file}"
unpack_rd_to_dir "${rd_file}" "${PAT_RD_DIR}"
patch_initrd_root "${PAT_RD_DIR}" "${PATCHED_RD_DIR}"
repack_rd
cp -f "${PATCHED_RD_BIN}" "${BOARD_OUT_DIR}/rd.bin"
msg "initrd done: ${BOARD_OUT_DIR}/rd.bin"