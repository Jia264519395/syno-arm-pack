#!/usr/bin/env bash
# qemu-arm64-test.sh — 在没有 PVE arm64 宿主的机器（x86）上用 QEMU TCG 软件模拟冒烟测试
#
#   --mode kernel : 直接 -kernel Image -initrd uInitrd（最快看 DSM 内核 + initrd 走到哪）
#   --mode uefi   : AAVMF 固件 + GPT 引导镜像（BOOTAA64.EFI → grub.cfg → Image → uInitrd），
#                   等价 PVE arm64 的 UEFI 引导路径
#
# 两者都会挂一块 virtio-scsi 空盘（模拟 PVE 的数据盘）和一张 virtio-net 网卡（user 网络，DHCP 10.0.2.15）。
# 输出在 build/pve-arm64/test/<mode>.log（串口全量日志）。
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SELF_DIR}/.." && pwd)"
MODE="kernel"
IMG=""
IMAGE="${PROJECT_DIR}/build/out/pve-arm64/ds423/Image"
INITRD="${PROJECT_DIR}/build/out/pve-arm64/ds423/uInitrd"
WORK="${PROJECT_DIR}/build/pve-arm64/test"
MEM=2048
SMP=2
TIMEOUT=180
DISK_GB=40
APPEND_EXTRA=""
NO_ACPI=0
CPU="max"
GIC=""

usage() {
  sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
  cat <<'EOF'

选项:
  --mode kernel|uefi       测试模式（默认 kernel）
  --img <path>             uefi 模式用：syno-arm-pve-arm64-ds423.img(.gz)
  --image <path>           kernel 模式的 Image（默认 build/out/pve-arm64/ds423/Image）
  --initrd <path>          kernel 模式的 uInitrd（默认 build/out/pve-arm64/ds423/uInitrd）
  --mem <MiB>              内存（默认 2048）
  --smp <N>                vCPU 数（默认 2）
  --timeout <秒>           跑多久自动杀进程（默认 180）
  --cpu <qemu cpu>         TCG CPU 模型（默认 max）
  --gic <2|3>              GIC 版本（默认 QEMU virt 默认值）
  --extra-append "..."     追加内核参数
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="$2"; shift 2 ;;
    --img) IMG="$2"; shift 2 ;;
    --image) IMAGE="$2"; shift 2 ;;
    --initrd) INITRD="$2"; shift 2 ;;
    --mem) MEM="$2"; shift 2 ;;
    --smp) SMP="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --cpu) CPU="$2"; shift 2 ;;
    --gic) GIC="$2"; shift 2 ;;
    --extra-append) APPEND_EXTRA="$2"; shift 2 ;;
    --no-acpi) NO_ACPI=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

need_cmd() { command -v "$1" >/dev/null 2>&1 || { echo "missing command: $1" >&2; exit 1; }; }
need_cmd qemu-system-aarch64
need_cmd qemu-img

mkdir -p "${WORK}"
LOG="${WORK}/${MODE}.log"
: > "${LOG}"

HOST_CPUS="$(nproc)"
T="$(mktemp -d "${WORK}/tmp.XXXXXX")"
cleanup() { rm -rf "${T}"; }
trap cleanup EXIT

# 用 raw 稀疏盘（某些 overlay/网络文件系统上 qcow2 的 fcntl 锁会失败）
DISK="${WORK}/data.img"
[ -s "${DISK}" ] || truncate -s "${DISK_GB}G" "${DISK}"

MACHINE_ARGS=(-M "virt")
[ -n "${GIC}" ] && MACHINE_ARGS=(-M "virt,gic-version=${GIC}")
COMMON_ARGS=(
  "${MACHINE_ARGS[@]}"
  -cpu "${CPU}" -smp "${SMP}" -m "${MEM}"
  -display none -monitor none -no-reboot
  -serial "file:${LOG}"
  -drive "file=${DISK},if=none,id=hd0,format=raw,cache=unsafe,file.locking=off"
  -device virtio-scsi-pci,id=scsi0
  -device scsi-hd,drive=hd0,bus=scsi0.0
  -nic user,model=virtio-net-pci
)

[ "${NO_ACPI}" = 1 ] && COMMON_ARGS+=(-no-acpi)

# PVE 风格的 virtio 杂项（rng/balloon）
COMMON_ARGS+=(
  -device virtio-rng-pci
  -device virtio-balloon-pci
)

if [ "${MODE}" = "kernel" ]; then
  [ -f "${IMAGE}" ] || { echo "missing Image: ${IMAGE}" >&2; exit 1; }
  [ -f "${INITRD}" ] || { echo "missing uInitrd: ${INITRD}" >&2; exit 1; }
  APPEND="root=/dev/md0 rw netif_num=1 syno_hw_version=DS423 syno_fw_version=M.115 uio_pdrv_genirq.of_id=generic-uio vender_format_version=2 vendor_format_version=2 fw_devlink=permissive swiotlb=32768 coherent_pool=4M console=ttyAMA0,115200n8 earlycon=pl011,0x9000000 ${APPEND_EXTRA}"
  echo "kernel: ${IMAGE}"
  echo "initrd: ${INITRD}"
  echo "append: ${APPEND}"
  echo "log   : ${LOG}"
  timeout "${TIMEOUT}" qemu-system-aarch64 "${COMMON_ARGS[@]}" \
    -kernel "${IMAGE}" -initrd "${INITRD}" -append "${APPEND}" || true
elif [ "${MODE}" = "uefi" ]; then
  [ -n "${IMG}" ] || { echo "--img is required in uefi mode" >&2; exit 1; }
  CODE="/usr/share/AAVMF/AAVMF_CODE.fd"
  VARS_TMPL="/usr/share/AAVMF/AAVMF_VARS.fd"
  [ -f "${CODE}" ] && [ -f "${VARS_TMPL}" ] || { echo "AAVMF firmware not found (apt install qemu-efi-aarch64)" >&2; exit 1; }
  VARS="${WORK}/AAVMF_VARS.fd"
  [ -f "${VARS}" ] || cp -f "${VARS_TMPL}" "${VARS}"
  BOOT_IMG="${IMG}"
  case "${IMG}" in
    *.gz) gzip -dc "${IMG}" > "${T}/boot.img"; BOOT_IMG="${T}/boot.img" ;;
  esac
  echo "firmware: ${CODE}"
  echo "boot img: ${IMG}"
  echo "log   : ${LOG}"
  timeout "${TIMEOUT}" qemu-system-aarch64 "${COMMON_ARGS[@]}" \
    -drive "if=pflash,format=raw,readonly=on,file=${CODE}" \
    -drive "if=pflash,format=raw,file=${VARS}" \
    -drive "file=${BOOT_IMG},if=none,id=boot0,format=raw,readonly=on,file.locking=off" \
    -device virtio-scsi-pci,id=scsi1 \
    -device scsi-hd,drive=boot0,bus=scsi1.0,bootindex=0 || true
else
  echo "unknown mode: ${MODE}" >&2; exit 2
fi

echo "---- log tail (${LOG}) ----"
tail -n 40 "${LOG}" | cut -c1-200