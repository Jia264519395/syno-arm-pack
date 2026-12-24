#!/usr/bin/env bash
# 编译 Synology 内核 → 产物 + 模块
#   arm32（s805-*）: linux-3.10.108 armada38x 基线 + meson8b 板级 → zImage + zImage.uImage + dtb + 模块
#   arm64（pve-arm64）: linux-5.10.55 rtd1619b + virtio/virt 选项 → Image + 模块
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SELF_DIR}/lib/board.sh"
# shellcheck source=common.sh
. "${SELF_DIR}/common.sh"

load_board_profile "${1:-}"

[ -d "${KERNEL_SRC}" ] || die "kernel source not found: ${KERNEL_SRC}
  先跑 ./build.sh fetch ${BOARD_ID} 下载 Synology 内核源码 + 工具链，或设置 KERNEL_SRC=..."
[ -f "${KERNEL_SRC}/Makefile" ] || die "not a kernel tree: ${KERNEL_SRC}"

ensure_cross_compile
need_cmd make
[ "${KERNEL_ARCH}" = "arm" ] && need_cmd mkimage

mkdir -p "${KERNEL_OUT_DIR}" "${KERNEL_OUT_DIR}/modules"

# ---- 1) 内核补丁系列（kernel/patches/<arch>/*.patch，按文件名顺序）------------
kp_dir="${PROJECT_DIR}/kernel/patches/${KERNEL_ARCH}"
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
elif [ -f "${KERNEL_SRC}/synoconfigs/${DSM_PLATFORM_ARCH}" ]; then
  warn "kernel/configs/${KERNEL_DEFCONFIG} 不存在，回退到 Synology 官方基线 synoconfigs/${DSM_PLATFORM_ARCH}"
  cp -f "${KERNEL_SRC}/synoconfigs/${DSM_PLATFORM_ARCH}" "${KERNEL_SRC}/.config"
elif [ -f "${KERNEL_SRC}/arch/${KERNEL_ARCH}/configs/${DSM_PLATFORM_ARCH}_defconfig" ]; then
  warn "kernel/configs/${KERNEL_DEFCONFIG} 不存在，回退到 arch/${KERNEL_ARCH}/configs/${DSM_PLATFORM_ARCH}_defconfig"
  cp -f "${KERNEL_SRC}/arch/${KERNEL_ARCH}/configs/${DSM_PLATFORM_ARCH}_defconfig" "${KERNEL_SRC}/.config"
else
  die "no defconfig ${cfg} and no baseline for ${DSM_PLATFORM_ARCH}"
fi
if [ "${KERNEL_ARCH}" = "arm" ] && [ -x "${KERNEL_SRC}/scripts/config" ]; then
  # Synology 的 armada38x 配置默认 CONFIG_MODULE_SIG=y，构建时需要 /lnxscripts/config/signing_key
  # （只随官方构建系统提供，GPL 包里没有）。社区构建关闭模块签名即可：
  #   - MODULE_SIG_FORCE 在官方配置里本来就是关的，所以预编译的 synobios.ko 照样能加载
  "${KERNEL_SRC}/scripts/config" --disable MODULE_SIG --disable MODULE_SIG_ALL \
    --disable SYNO_MODULE_SIG_BLACKLIST 2>/dev/null || true
fi
(
  cd "${KERNEL_SRC}"
  yes "" | make ARCH="${KERNEL_ARCH}" CROSS_COMPILE="${CROSS_COMPILE}" olddefconfig >/dev/null 2>&1 || \
    die "olddefconfig failed"
)

# ---- 3) DTS 放进内核树（arm32 需要；arm64 的 QEMU virt DTB 由 QEMU 生成）-------------
if [ "${KERNEL_ARCH}" = "arm" ] && [ -n "${DTB_NAME}" ]; then
  dts_src="${PROJECT_DIR}/kernel/dts/${DTB_NAME%.dtb}.dts"
  if [ -f "${dts_src}" ]; then
    cp -f "${dts_src}" "${KERNEL_SRC}/arch/arm/boot/dts/"
    msg "installed dts: arch/arm/boot/dts/${DTB_NAME%.dtb}.dts"
  fi
fi

# ---- 4) 编译 -----------------------------------------------------------------
if [ "${KERNEL_ARCH}" = "arm" ]; then
  build_targets=("zImage" "modules")
else
  build_targets=("${KERNEL_TARGET}" "modules")
fi
msg "building kernel: ARCH=${KERNEL_ARCH} CROSS_COMPILE=${CROSS_COMPILE} targets=${build_targets[*]} (gcc: $(${CROSS_COMPILE}gcc -dumpversion 2>/dev/null || echo unknown))"
(
  cd "${KERNEL_SRC}"
  make ARCH="${KERNEL_ARCH}" CROSS_COMPILE="${CROSS_COMPILE}" HOSTCFLAGS="-Wall -fcommon" \
    -j"${JOBS}" "${build_targets[@]}" 2>&1 | tee "${KERNEL_OUT_DIR}/build.log" | tail -n 5
) || die "kernel build failed, see ${KERNEL_OUT_DIR}/build.log"

built_image="${KERNEL_SRC}/${KERNEL_IMAGE_REL}"
[ -f "${built_image}" ] || die "no ${KERNEL_TARGET} produced at ${built_image}"

# ---- 5) 产出 -----------------------------------------------------------------
cp -f "${built_image}" "${KERNEL_IMAGE}"
msg "kernel image: ${KERNEL_IMAGE} ($(stat -c%s "${KERNEL_IMAGE}") bytes)"

if [ "${KERNEL_ARCH}" = "arm" ]; then
  mkimage -A arm -O linux -T kernel -C none \
    -a "${KERNEL_LOAD_ADDR}" -e "${KERNEL_ENTRY_ADDR}" \
    -n "DSM ${DSM_MODEL} ${BOARD_ID}" -d "${KERNEL_IMAGE}" "${KERNEL_UIMAGE}" >/dev/null
  msg "kernel uImage: ${KERNEL_UIMAGE}"

  # DTB：优先 make dtbs，失败则直接 cpp + dtc
  dtb_built="${KERNEL_SRC}/arch/arm/boot/dts/${DTB_NAME}"
  if [ -n "${DTB_NAME}" ] && [ ! -f "${dtb_built}" ]; then
    (cd "${KERNEL_SRC}" && make ARCH="${KERNEL_ARCH}" CROSS_COMPILE="${CROSS_COMPILE}" dtbs >/dev/null 2>&1) || true
  fi
  if [ -n "${DTB_NAME}" ] && [ -f "${dtb_built}" ]; then
    cp -f "${dtb_built}" "${KERNEL_DTB_OUT}"
    msg "dtb: ${KERNEL_DTB_OUT}"
  elif [ -n "${DTB_NAME}" ]; then
    dts_in="${KERNEL_SRC}/arch/arm/boot/dts/${DTB_NAME%.dtb}.dts"
    if [ -f "${dts_in}" ]; then
      msg "compiling dtb directly: ${DTB_NAME}"
      (cd "${KERNEL_SRC}" && "${CROSS_COMPILE}cpp" -nostdinc -Iinclude -Iarch/arm/boot/dts -undef -x assembler-with-cpp \
        "${dts_in}" | dtc -I dts -O dtb -o "${KERNEL_DTB_OUT}" 2>/dev/null) || \
        warn "dtb compile failed (dts 可能还依赖内核头文件里的宏)"
    fi
    [ -f "${KERNEL_DTB_OUT}" ] || warn "no dtb produced for ${DTB_NAME}"
  fi
fi

# ---- 6) 模块（Synology 树是 in-tree 构建，.ko 散在各目录）-------------------------
find "${KERNEL_SRC}" -name '*.ko' -newer "${KERNEL_SRC}/Makefile" -print0 2>/dev/null | \
  while IFS= read -r -d '' ko; do cp -f "${ko}" "${KERNEL_OUT_DIR}/modules/"; done
mod_count="$(find "${KERNEL_OUT_DIR}/modules" -name '*.ko' | wc -l)"
msg "modules collected: ${mod_count} -> ${KERNEL_OUT_DIR}/modules"
if [ -f "${KERNEL_OUT_DIR}/modules/syno_hddmon.ko" ]; then
  msg "syno_hddmon.ko present"
else
  warn "syno_hddmon.ko not built (检查 defconfig 的 CONFIG_SYNO_... 选项)"
fi

# ---- 7) 记录 vermagic，便于和 PAT 里的预编译模块对照 ----------------------------
modinfo_line() { strings -a "$1" 2>/dev/null | grep -m1 '^vermagic=' || true; }
built_ko="$(find "${KERNEL_SRC}" -name '8021q.ko' -o -name 'virtio_blk.ko' 2>/dev/null | head -1)"
[ -n "${built_ko}" ] && msg "built module vermagic: $(modinfo_line "${built_ko}")"
if [ -f "${PATCHED_RD_DIR}/usr/lib/modules/synobios.ko" ]; then
  msg "PAT synobios.ko vermagic: $(modinfo_line "${PATCHED_RD_DIR}/usr/lib/modules/synobios.ko")"
fi