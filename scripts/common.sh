#!/usr/bin/env bash
# 公共函数库：PAT 下载/解包、initrd 解包/重打包（arm32: uImage+LZMA cpio；arm64: 裸 LZMA cpio）、synoinfo 修补。
# 依赖：curl、xz(lzma)、cpio、mkimage(u-boot-tools)、fdtput/fdtget(device-tree-compiler)、g++/libsodium/msgpack（构建 SynoXtract）

msg()  { printf '[syno-arm] %s\n' "$*" >&2; }
warn() { printf '[syno-arm] warning: %s\n' "$*" >&2; }
die()  { printf '[syno-arm] error: %s\n' "$*" >&2; exit 1; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "missing required command: $1${2:+ ($2)}"
}

need_file() {
  [ -r "$1" ] || die "missing required file: $1${2:+ ($2)}"
}

# ---------------------------------------------------------------------------
# PAT 版本 → build number
# ---------------------------------------------------------------------------
pat_build_for_version() {
  case "${1:-7.4.1}" in
    7.4.1) printf '90080\n' ;;
    7.4)   printf '90075\n' ;;
    7.2.2) printf '72806\n' ;;
    7.1.1) printf '42962\n' ;;
    *) die "unsupported DSM_PAT_VERSION: $1 (supported: 7.4.1 7.4 7.2.2 7.1.1)" ;;
  esac
}

# PAT 文件名里机型的官方大小写（DSM_DS216j_90080.pat 之类）
pat_model_name() {
  case "${1:-DS116}" in
    DS216J) printf 'DS216j\n' ;;
    DS218J) printf 'DS218j\n' ;;
    DS416J) printf 'DS416j\n' ;;
    DS416SLIM) printf 'DS416slim\n' ;;
    DS419SLIM) printf 'DS419slim\n' ;;
    *) printf '%s\n' "${1:-DS116}" ;;
  esac
}

pat_url() {
  local ver="${DSM_PAT_VERSION:-7.4.1}"
  local build model_upper
  build="$(pat_build_for_version "${ver}")"
  model_upper="$(printf '%s' "${DSM_MODEL}" | tr '[:lower:]' '[:upper:]')"
  local pat_model
  pat_model="$(pat_model_name "${DSM_MODEL}")"
  printf 'https://global.synologydownload.com/download/DSM/release/%s/%s/DSM_%s_%s.pat\n' \
    "${ver}" "${build}" "${pat_model}" "${build}"
}

pat_local_file() {
  local ver="${DSM_PAT_VERSION:-7.4.1}"
  local build pat_model
  build="$(pat_build_for_version "${ver}")"
  pat_model="$(pat_model_name "${DSM_MODEL}")"
  printf '%s/DSM_%s_%s.pat\n' "${DOWNLOAD_DIR}" "${pat_model}" "${build}"
}

download_pat() {
  local url dest
  url="$(pat_url)"
  dest="$(pat_local_file)"
  mkdir -p "${DOWNLOAD_DIR}"
  if [ -s "${dest}" ]; then
    msg "PAT already downloaded: ${dest}"
  else
    msg "downloading PAT: ${url}"
    need_cmd curl
    curl -fL --retry 3 -C - -o "${dest}" "${url}" || die "failed to download PAT from ${url}"
  fi
  [ -s "${dest}" ] || die "PAT file is empty: ${dest}"
  printf '%s\n' "${dest}"
}

# ---------------------------------------------------------------------------
# SynoXtract（PAT 解密/解包）
# ---------------------------------------------------------------------------
ensure_synoxtract() {
  local src_dir="${PROJECT_DIR}/tools/SynoXtract"
  local bin="${SYNOXTRACT_BIN:-${BUILD_ROOT}/tools/synoxtract}"

  if [ -x "${bin}" ]; then
    printf '%s\n' "${bin}"
    return 0
  fi

  [ -f "${src_dir}/main.cpp" ] || \
    die "SynoXtract source not found at ${src_dir}; run: git submodule update --init --recursive"

  msg "building SynoXtract -> ${bin}"
  need_cmd g++
  mkdir -p "$(dirname "${bin}")"
  g++ -std=c++17 -O2 -DMSGPACK_NO_BOOST "${src_dir}/main.cpp" -lsodium -o "${bin}" || \
    die "failed to compile SynoXtract (need libsodium-dev + msgpack headers, e.g. libmsgpack-dev)"
  chmod 0755 "${bin}"
  printf '%s\n' "${bin}"
}

# ---------------------------------------------------------------------------
# uImage 判定与 initrd 解包 / 重打包
# ---------------------------------------------------------------------------
# 群晖 armada38x 的 rd.bin 是 u-boot legacy uImage（64 字节头）包着 LZMA cpio。
# 用前 4 字节魔数 0x27051956 判断。
is_uimage() {
  local magic
  [ -r "$1" ] || return 1
  magic="$(od -An -tx1 -N4 "$1" | tr -d ' \n')"
  [ "${magic}" = "27051956" ]
}

# decompress_lzma < in > out
decompress_lzma() {
  lzma -dc
}

compact_lzma() {
  # -9 与群晖相当；-T 不可用于 lzma 格式，保持单线程
  lzma -9 -c
}

# uimage_payload <file> > payload   (剥离 64 字节 legacy uImage 头)
uimage_payload() {
  dd if="$1" bs=64 skip=1 2>/dev/null
}

# unpack_rd_to_dir <rd.bin> <dir>
unpack_rd_to_dir() {
  local rd="$1" dir="$2"
  need_file "${rd}"
  need_cmd cpio
  mkdir -p "${dir}"
  (
    cd "${dir}"
    if is_uimage "${rd}"; then
      uimage_payload "${rd}" | decompress_lzma 2>/dev/null | cpio -idm --quiet 2>/dev/null || true
    else
      decompress_lzma <"${rd}" 2>/dev/null | cpio -idm --quiet 2>/dev/null || true
    fi
  )
  [ -f "${dir}/linuxrc.syno.impl" ] || [ -f "${dir}/linuxrc.syno" ] || \
    die "failed to unpack initrd from ${rd} (no linuxrc.syno.impl)"
}

# copy_initrd_root <src_dir> <dst_dir>
copy_initrd_root() {
  local src="$1" dst="$2"
  rm -rf "${dst}"
  mkdir -p "${dst}"
  # cp -a 保留符号链接/权限；dev 下的设备节点在非 root 环境会失败，忽略
  (cd "${src}" && tar --numeric-owner -cf - . 2>/dev/null) | (cd "${dst}" && tar --numeric-owner -xpf - 2>/dev/null) || true
  [ -d "${dst}/etc" ] || die "failed to copy initrd root ${src} -> ${dst}"
}

# pack_dir_to_rd <root_dir> <out_rd.bin> <image_name>
# INITRD_FORMAT=uimage     → 64 字节 legacy uImage 头 + LZMA cpio（armada38x / arm32）
# INITRD_FORMAT=lzma-cpio  → 裸 LZMA cpio（rtd1619b / arm64，PAT 里原样）
pack_dir_to_rd() {
  local root="$1" out="$2" name="$3"
  local payload
  need_cmd cpio need_cmd lzma
  mkdir -p "$(dirname "${out}")"
  payload="$(mktemp "${TMPDIR:-/tmp}/rd-payload.XXXXXX")"
  (
    cd "${root}"
    find . -print0 | cpio --null -o -H newc --owner=0:0 --quiet | compact_lzma > "${payload}"
  ) || die "failed to pack initrd root ${root}"
  case "${INITRD_FORMAT:-uimage}" in
    uimage)
      need_cmd mkimage
      mkimage -A arm -O linux -T ramdisk -C none \
        -a "${RAMDISK_LOAD_ADDR}" -e "${RAMDISK_LOAD_ADDR}" \
        -n "${name}" -d "${payload}" "${out}" >/dev/null || die "mkimage failed for ${out}"
      ;;
    lzma-cpio)
      mv -f "${payload}" "${out}"
      ;;
    *) die "unsupported INITRD_FORMAT: ${INITRD_FORMAT}" ;;
  esac
  rm -f "${payload}"
  msg "packed rd.bin: ${out} ($(du -h "${out}" | awk '{print $1}'))"
}

# ---------------------------------------------------------------------------
# initrd 修补
# ---------------------------------------------------------------------------
apply_patch_series() {
  local p
  shopt -s nullglob
  for p in "${PATCH_ROOT_DIR}"/[0-9][0-9][0-9][0-9]-*.patch; do
    msg "applying initrd patch: $(basename "${p}")"
    patch -p0 <"${p}" || die "failed to apply ${p}"
  done
  shopt -u nullglob
}

set_synoinfo_kv() {
  local synoinfo="$1" key="$2" value="$3"
  if grep -q "^${key}=" "${synoinfo}"; then
    sed -i "s|^${key}=.*|${key}=\"${value}\"|" "${synoinfo}"
  else
    printf '%s="%s"\n' "${key}" "${value}" >>"${synoinfo}"
  fi
}

validate_max_disks() {
  local max_disks="$1"
  case "${max_disks}" in
    ''|*[!0-9]*) die "SYNO_MAX_DISKS must be a positive integer" ;;
  esac
  [ "${max_disks}" -gt 0 ] || die "SYNO_MAX_DISKS must be greater than zero"
}

# 盘位适配只动 synoinfo.conf：
#   - SYNO_MAX_DISKS 非空时改 maxdisks / 端口掩码 / max_sys_raid_disks（S805 没有 SATA，DS116 无 model.dtb）；
#   - 空则沿用 PAT 自带的官方值（arm64 PVE 直接用 DS423 的 maxdisks=4 / internalportcfg）。
# 另外统一关掉 LED 亮度/行为（没有群晖的 i2c 调光芯片，scemd 会 6 秒一条报错刷日志）。
patch_synoinfo() {
  local max_disks="${SYNO_MAX_DISKS:-}"
  local internal_cfg="${SYNO_INTERNAL_PORTCFG:-}"
  local usb_cfg="${SYNO_USB_PORTCFG:-}"
  local synoinfo

  if [ -n "${max_disks}" ]; then
    validate_max_disks "${max_disks}"
    msg "patching initrd synoinfo (maxdisks=${max_disks} internal=${internal_cfg:-unchanged} usb=${usb_cfg:-unchanged})"
  else
    msg "keeping PAT synoinfo disk layout (SYNO_MAX_DISKS unset)"
  fi
  for synoinfo in \
    "${PATCHED_RD_DIR}/etc/synoinfo.conf" \
    "${PATCHED_RD_DIR}/etc.defaults/synoinfo.conf"; do
    need_file "${synoinfo}"
    if [ -n "${max_disks}" ]; then
      set_synoinfo_kv "${synoinfo}" maxdisks "${max_disks}"
      [ -n "${internal_cfg}" ] && set_synoinfo_kv "${synoinfo}" internalportcfg "${internal_cfg}"
      [ -n "${usb_cfg}" ] && set_synoinfo_kv "${synoinfo}" usbportcfg "${usb_cfg}"
      if grep -q '^max_sys_raid_disks=' "${synoinfo}" || grep -q '^supportraid="yes"' "${synoinfo}"; then
        set_synoinfo_kv "${synoinfo}" max_sys_raid_disks "${max_disks}"
      fi
    fi
    if grep -q '^support_led_brightness_adjustment=' "${synoinfo}"; then
      set_synoinfo_kv "${synoinfo}" support_led_brightness_adjustment "no"
    fi
    if grep -q '^support_led_behavior_v2=' "${synoinfo}"; then
      set_synoinfo_kv "${synoinfo}" support_led_behavior_v2 "no"
    fi
  done
}

# Synology 预编译模块替换（可选）：与 Synology 3.10.108 同 ABI 编译出来的 syno_hddmon.ko
install_syno_hddmon() {
  local src="${SYNO_HDDMON_KO:-}"
  local dst="${PATCHED_RD_DIR}/usr/lib/modules/syno_hddmon.ko"
  [ -f "${src}" ] || {
    msg "syno_hddmon.ko not found (${src:-unset}), keeping factory modules"
    return 0
  }
  [ -d "$(dirname "${dst}")" ] || mkdir -p "$(dirname "${dst}")"
  msg "replacing syno_hddmon.ko from ${src}"
  install -m 0644 "${src}" "${dst}"
}

# 把内核编译出来的额外模块（.ko）打包进 initrd 的 /usr/lib/modules，
# 供 DSM rootfs 启动后 udev/insmod 使用（例如 dwmac-meson8b、mmc 等，若没做成 built-in）
stage_extra_modules() {
  local src="${KERNEL_OUT_DIR}/modules"
  local dst="${PATCHED_RD_DIR}/usr/lib/s805-modules"
  local list="${S805_EXTRA_MODULES:-}"
  local ko base count=0

  [ -n "${list}" ] || { msg "S805_EXTRA_MODULES not set, skip extra module staging"; return 0; }
  [ -d "${src}" ] || { warn "no module dir ${src}, skip extra module staging"; return 0; }

  rm -rf "${dst}"
  mkdir -p "${dst}"
  for base in ${list}; do
    ko="${src}/${base}.ko"
    [ -f "${ko}" ] || { warn "module not built: ${base}.ko"; continue; }
    cp -f "${ko}" "${dst}/"
    chmod 0644 "${dst}/${base}.ko"
    count=$((count + 1))
  done
  if [ "${count}" -gt 0 ]; then
    tar -C "${dst}" --owner=0 --group=0 -czf "${dst}/modules.tar.gz" .
    rm -f "${dst}"/*.ko
    msg "staged ${count} extra kernel modules into initrd"
  else
    rmdir "${dst}" 2>/dev/null || true
  fi
}

write_initrd_meta() {
  local meta_file="$1"
  cat > "${meta_file}" <<EOF
BOARD_ID=${BOARD_ID}
SOC=${SOC}
DSM_MODEL=${DSM_MODEL}
DSM_PLATFORM=${DSM_PLATFORM_ARCH}
DSM_PAT_VERSION=${DSM_PAT_VERSION}
DSM_KERNEL_SERIES=${DSM_KERNEL_SERIES}
ROOT_DEVICE=${ROOT_DEVICE}
SATA_SLOT_MODE=${SATA_SLOT_MODE}
SYNO_MAX_DISKS=${SYNO_MAX_DISKS}
ENABLE_BOOTANIM=${ENABLE_BOOTANIM:-0}
EOF
}

# patch_initrd_root <src_dir> <dst_dir>
patch_initrd_root() {
  local src_dir="${1:-${PAT_RD_DIR}}"
  local dst_dir="${2:-${PATCHED_RD_DIR}}"

  copy_initrd_root "${src_dir}" "${dst_dir}"
  PATCHED_RD_DIR="${dst_dir}"
  chmod u+r "${PATCHED_RD_DIR}/etc/shadow" "${PATCHED_RD_DIR}/etc.defaults/shadow" 2>/dev/null || true

  (
    cd "${PATCHED_RD_DIR}"
    apply_patch_series
  )

  patch_synoinfo
  ENABLE_BOOTANIM="${ENABLE_BOOTANIM:-0}" SOC="${SOC}" ARCH="${KERNEL_ARCH}" BOARD_ID="${BOARD_ID}" \
    "${PROJECT_DIR}/${INITRD_PATCH_SCRIPT}" "${PATCHED_RD_DIR}"

  install_syno_hddmon
  stage_extra_modules
  write_initrd_meta "${MODEL_BUILD_DIR}/initrd.meta"
  msg "initrd patched: ${PATCHED_RD_DIR}"
}

# extract_pat <pat_file> ：解 PAt → PAT_EXTRACT_DIR + PAT_RD_DIR
extract_pat() {
  local pat_file="$1"
  local synoxtract build

  rm -rf "${PAT_EXTRACT_DIR}" "${PAT_RD_DIR}"
  mkdir -p "${PAT_EXTRACT_DIR}" "${PAT_RD_DIR}"

  synoxtract="$(ensure_synoxtract)"
  build="$(pat_build_for_version "${DSM_PAT_VERSION:-7.4.1}")"
  PAT_BUILD="${build}"

  msg "extracting PAT: ${pat_file}"
  "${synoxtract}" -i "${pat_file}" -d "${PAT_EXTRACT_DIR}" -f VERSION rd.bin zImage >/dev/null || \
    die "SynoXtract failed on ${pat_file}"

  need_file "${PAT_EXTRACT_DIR}/rd.bin" "PAT 里没有 rd.bin"
  need_file "${PAT_EXTRACT_DIR}/zImage" "PAT 里没有 zImage"

  msg "kernel in PAT: $(file -b "${PAT_EXTRACT_DIR}/zImage" | cut -c1-80)"
  msg "initrd in PAT: $(file -b "${PAT_EXTRACT_DIR}/rd.bin" | cut -c1-80)"

  unpack_rd_to_dir "${PAT_EXTRACT_DIR}/rd.bin" "${PAT_RD_DIR}"
  msg "initrd root extracted to ${PAT_RD_DIR}"
}

# repack_rd ：PATCHED_RD_DIR → PATCHED_RD_BIN（uImage）
repack_rd() {
  local build="${PAT_BUILD:-$(pat_build_for_version "${DSM_PAT_VERSION:-7.4.1}")}"
  local name="synology_${DSM_PLATFORM_ARCH}_${PAT_MODEL} ${build}"
  pack_dir_to_rd "${PATCHED_RD_DIR}" "${PATCHED_RD_BIN}" "${name}"
}