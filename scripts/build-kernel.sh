#!/usr/bin/env bash
# 编译 Synology linux-3.10.108 (armada38x) + meson8b 板级移植 → zImage.uImage + dtb + 模块
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SELF_DIR}/lib/board.sh"
# shellcheck source=common.sh
. "${SELF_DIR}/common.sh"

load_board_profile "${1:-}"

[ -d "${KERNEL_SRC}" ] || die "kernel source not found: ${KERNEL_SRC}
  先跑 ./build.sh fetch 下载 Synology linux-3.10.x-bsp + 工具链，或设置 KERNEL_SRC=..."
[ -f "${KERNEL_SRC}/Makefile" ] || die "not a kernel tree: ${KERNEL_SRC}"

ensure_cross_compile
need_cmd mkimage
need_cmd make

mkdir -p "${KERNEL_OUT_DIR}" "${KERNEL_OUT_DIR}/modules"

# ---- 1) 内核补丁系列（kernel/patches/*.patch，按文件名顺序）-------------------
kp_dir="${PROJECT_DIR}/kernel/patches"
if compgen -G "${kp_dir}/*.patch" >/dev/null 2>&1; then
  for p in "${kp_dir}"/*.patch; do
    if patch -d "${KERNEL_SRC}" -p1 -R --dry-run -s <"${p}" >/dev/null 2>&1; then
      msg "kernel patch already applied: $(basename "${p}")"
    else
      msg "applying kernel patch: $(basename "${p}")"
      patch -d "${KERNEL_SRC}" -p1 -N --no-backup-if-mismatch <"${p}" || \
        die "failed to apply kernel patch $(basename "${p}")"
    fi
  done
fi

# ---- 2) 配置 -----------------------------------------------------------------
cfg="${PROJECT_DIR}/kernel/configs/${KERNEL_DEFCONFIG}"
if [ -f "${cfg}" ]; then
  msg "using defconfig: ${cfg}"
  cp -f "${cfg}" "${KERNEL_SRC}/.config"
else
  base="${KERNEL_SRC}/synoconfigs/${DSM_PLATFORM_ARCH}"
  [ -f "${base}" ] || die "no defconfig ${cfg} and no baseline ${base}"
  warn "kernel/configs/${KERNEL_DEFCONFIG} 不存在，回退到 Synology 官方基线 synoconfigs/${DSM_PLATFORM_ARCH}"
  cp -f "${base}" "${KERNEL_SRC}/.config"
fi
# Synology 的 armada38x 配置默认 CONFIG_MODULE_SIG=y，构建时需要 /lnxscripts/config/signing_key
# （只随官方构建系统提供，GPL 包里没有）。社区构建关闭模块签名即可：
#   - MODULE_SIG_FORCE 在官方配置里本来就是关的，所以预编译的 synobios.ko 照样能加载
if [ -x "${KERNEL_SRC}/scripts/config" ]; then
  "${KERNEL_SRC}/scripts/config" --disable MODULE_SIG --disable MODULE_SIG_ALL \
    --disable SYNO_MODULE_SIG_BLACKLIST 2>/dev/null || true
fi
(
  cd "${KERNEL_SRC}"
  yes "" | make ARCH="${KERNEL_ARCH}" CROSS_COMPILE="${CROSS_COMPILE}" oldconfig >/dev/null 2>&1 || \
    die "oldconfig failed"
)

# ---- 3) DTS 放进内核树 -------------------------------------------------------
dts_src="${PROJECT_DIR}/kernel/dts/${DTB_NAME%.dtb}.dts"
if [ -f "${dts_src}" ]; then
  cp -f "${dts_src}" "${KERNEL_SRC}/arch/arm/boot/dts/"
  msg "installed dts: arch/arm/boot/dts/${DTB_NAME%.dtb}.dts"
fi

# ---- 4) 编译 -----------------------------------------------------------------
msg "building kernel: ARCH=${KERNEL_ARCH} CROSS_COMPILE=${CROSS_COMPILE} (gcc: $(${CROSS_COMPILE}gcc -dumpversion 2>/dev/null || echo unknown))"
(
  cd "${KERNEL_SRC}"
  # 3.10 + gcc12：老 dtc 需要 -fcommon（yylloc 多重定义）
  make ARCH="${KERNEL_ARCH}" CROSS_COMPILE="${CROSS_COMPILE}" HOSTCFLAGS="-Wall -fcommon" \
    -j"${JOBS}" zImage modules 2>&1 | tee "${KERNEL_OUT_DIR}/build.log" | tail -n 5
  mkdir -p "${KERNEL_OUT_DIR}"
) || die "kernel build failed, see ${KERNEL_OUT_DIR}/build.log"

[ -f "${KERNEL_SRC}/arch/arm/boot/zImage" ] || die "no zImage produced"

# ---- 5) 产出 -----------------------------------------------------------------
cp -f "${KERNEL_SRC}/arch/arm/boot/zImage" "${KERNEL_OUT_DIR}/zImage"
mkimage -A arm -O linux -T kernel -C none \
  -a "${KERNEL_LOAD_ADDR}" -e "${KERNEL_ENTRY_ADDR}" \
  -n "DSM ${DSM_MODEL} s805" -d "${KERNEL_OUT_DIR}/zImage" "${KERNEL_UIMAGE}" >/dev/null
msg "kernel uImage: ${KERNEL_UIMAGE}"

# DTB：优先 make dtbs，失败则直接 cpp + dtc
dtb_built="${KERNEL_SRC}/arch/arm/boot/dts/${DTB_NAME}"
if [ ! -f "${dtb_built}" ]; then
  (cd "${KERNEL_SRC}" && make ARCH="${KERNEL_ARCH}" CROSS_COMPILE="${CROSS_COMPILE}" dtbs >/dev/null 2>&1) || true
fi
if [ -f "${dtb_built}" ]; then
  cp -f "${dtb_built}" "${KERNEL_DTB_OUT}"
  msg "dtb: ${KERNEL_DTB_OUT}"
else
  dts_in="${KERNEL_SRC}/arch/arm/boot/dts/${DTB_NAME%.dtb}.dts"
  if [ -f "${dts_in}" ]; then
    msg "compiling dtb directly: ${DTB_NAME}"
    (cd "${KERNEL_SRC}" && "${CROSS_COMPILE}cpp" -nostdinc -Iinclude -Iarch/arm/boot/dts -undef -x assembler-with-cpp \
      "${dts_in}" | dtc -I dts -O dtb -o "${KERNEL_DTB_OUT}" 2>/dev/null) || \
      warn "dtb compile failed (dts 可能还依赖内核头文件里的宏)"
  fi
  [ -f "${KERNEL_DTB_OUT}" ] || warn "no dtb produced for ${DTB_NAME}"
fi

# ---- 6) 模块 ---------------------------------------------------------------
find "${KERNEL_SRC}" -name '*.ko' -newer "${KERNEL_SRC}/Makefile" -print0 2>/dev/null | \
  while IFS= read -r -d '' ko; do cp -f "${ko}" "${KERNEL_OUT_DIR}/modules/"; done
mod_count="$(find "${KERNEL_OUT_DIR}/modules" -name '*.ko' | wc -l)"
msg "modules collected: ${mod_count} -> ${KERNEL_OUT_DIR}/modules"
if [ -f "${KERNEL_OUT_DIR}/modules/syno_hddmon.ko" ]; then
  msg "syno_hddmon.ko present"
else
  warn "syno_hddmon.ko not built (检查 defconfig 的 CONFIG_SYNO_... 选项)"
fi