#!/usr/bin/env bash
# pve-arm64-vm.sh — 在 arm64 版 Proxmox VE（9.2+）上创建一台群晖 DSM 虚拟机（RR 式一键脚本）
#
# 做的事和 RROrg/rr 的 scripts/pve.sh 类似，但针对 arm64：
#   - arch aarch64 / 机型 virt / 固件 OVMF(AAVMF)（arm64 上只有 UEFI，没有 SeaBIOS）
#   - 引导盘 = 本仓库产出的 syno-arm-pve-arm64-<model>.img.gz（GPT: FAT32 ESP + GRUB arm64 + DSM 内核/initrd）
#   - 数据盘 = virtio-scsi 虚拟磁盘（DSM 安装/存储用；DS423 身份下每块盘 = 一个内置盘位）
#   - 网卡 virtio-net，串口 PL011 → PVE serial0 socket（qm terminal 可直接看 DSM 内核日志）
#
# 用法（在 PVE arm64 宿主机上以 root 运行）：
#   scripts/pve-arm64-vm.sh --img ./syno-arm-pve-arm64-ds423.img.gz
#   scripts/pve-arm64-vm.sh --img ... --vmid 120 --storage local-lvm --bridge vmbr0 --cores 3 --memory 4096 --data 64
#   scripts/pve-arm64-vm.sh --img ... --dry-run        # 只打印将执行的 qm 命令
set -euo pipefail

IMG=""
VMID=""
STORAGE=""
BRIDGE=""
NAME="syno-dsm-arm64"
CORES=2
MEMORY=4096
DATA_GB=64
ONBOOT=1
DRY=0

usage() {
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
  cat <<'EOF'

选项:
  --img <path>        引导镜像（syno-arm-pve-arm64-*.img 或 .img.gz）
  --vmid <N>          指定 VMID（默认取现有最大 + 1）
  --storage <name>    PVE 存储（默认取 pvesm 里带 images 的 local 存储）
  --bridge <name>     网桥（默认 /etc/network/interfaces 里第一个 vmbr）
  --name <name>       虚拟机名（默认 syno-dsm-arm64）
  --cores <N>         CPU 核数（默认 2）
  --memory <MiB>      内存（默认 4096）
  --data <GB>         数据盘大小（默认 64；0 = 不建数据盘）
  --onboot <0|1>      开机自启（默认 1）
  --dry-run           只打印命令，不执行
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --img) IMG="$2"; shift 2 ;;
    --vmid) VMID="$2"; shift 2 ;;
    --storage) STORAGE="$2"; shift 2 ;;
    --bridge) BRIDGE="$2"; shift 2 ;;
    --name) NAME="$2"; shift 2 ;;
    --cores) CORES="$2"; shift 2 ;;
    --memory) MEMORY="$2"; shift 2 ;;
    --data) DATA_GB="$2"; shift 2 ;;
    --onboot) ONBOOT="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

die() { echo "error: $*" >&2; exit 1; }
run() { echo "+ $*"; [ "$DRY" = 1 ] || "$@"; }

[ -n "${IMG}" ] || { usage >&2; exit 2; }
[ -f "${IMG}" ] || die "image not found: ${IMG}"

ARCH="$(uname -m)"
if [ "${ARCH}" != "aarch64" ]; then
  echo "warning: 当前宿主机是 ${ARCH}，不是 aarch64；PVE arm64 虚拟机只能在 arm64 节点上运行（x86 节点只能 TCG 软件模拟，PVE 不支持）" >&2
fi
if ! command -v qm >/dev/null 2>&1; then
  die "not a Proxmox VE host (qm not found)"
fi

[ -n "${STORAGE}" ] || STORAGE="$(pvesm status -content images 2>/dev/null | awk 'NR>1 {print $1}' | grep -E 'local' | tail -1 || true)"
[ -n "${STORAGE}" ] || die "no storage with images content; pass --storage"
[ -n "${BRIDGE}" ] || BRIDGE="$(awk -F: '/^iface vmbr/ {print $1}' /etc/network/interfaces 2>/dev/null | awk '{print $2}' | head -1 || true)"
[ -n "${BRIDGE}" ] || die "no vmbr bridge found; pass --bridge"
if [ -z "${VMID}" ]; then
  LAST="$(qm list 2>/dev/null | awk 'NR>1{print $1}' | sort -n | tail -1 || true)"
  VMID=$(( ${LAST:-99} + 1 ))
fi

# 解压 .img.gz（qm importdisk 只认未压缩镜像）
SRC_IMG="${IMG}"
TMP_IMG=""
case "${IMG}" in
  *.gz)
    TMP_IMG="$(mktemp "/var/tmp/syno-arm-${VMID}-XXXXXX.img")"
    echo "decompressing ${IMG} -> ${TMP_IMG}"
    gzip -dc "${IMG}" > "${TMP_IMG}"
    SRC_IMG="${TMP_IMG}"
    ;;
esac
cleanup_tmp() { [ -n "${TMP_IMG}" ] && rm -f "${TMP_IMG}"; }
trap cleanup_tmp EXIT

echo "Creating VM ${VMID} (${NAME}) on ${STORAGE} / ${BRIDGE} ..."
run qm create "${VMID}" \
  --name "${NAME}" \
  --ostype l26 \
  --arch aarch64 \
  --machine virt \
  --bios ovmf \
  --cpu host \
  --sockets 1 --cores "${CORES}" --memory "${MEMORY}" \
  --scsihw virtio-scsi-pci \
  --efidisk0 "${STORAGE}:4,efitype=4m,pre-enrolled-keys=0" \
  --acpi 0 \
  --net0 "virtio,bridge=${BRIDGE}" \
  --serial0 socket \
  --onboot "${ONBOOT}"

if [ "${DRY}" = 1 ]; then
  echo "(dry-run) 将执行: qm importdisk ${VMID} ${SRC_IMG} ${STORAGE} --format raw"
  echo "(dry-run) 将执行: qm set ${VMID} --scsi0 <imported-disk> ; --boot order=scsi0 ; --scsi1 ${STORAGE}:${DATA_GB}G"
  exit 0
fi

IMPORT_OUT="$(qm importdisk "${VMID}" "${SRC_IMG}" "${STORAGE}" --format raw 2>&1)" || {
  echo "${IMPORT_OUT}" >&2
  echo "qm importdisk failed, destroying VM ${VMID}" >&2
  qm destroy "${VMID}" --purge >/dev/null 2>&1 || true
  exit 1
}
echo "${IMPORT_OUT}"
BOOT_DISK="$(printf '%s\n' "${IMPORT_OUT}" | sed -n "s/.*'\([^']*\)'.*/\1/p" | head -1)"
if [ -z "${BOOT_DISK}" ] || ! qm set "${VMID}" --scsi0 "${BOOT_DISK}" --boot "order=scsi0"; then
  echo "failed to attach imported boot disk (${BOOT_DISK:-?}); destroying VM ${VMID}" >&2
  qm destroy "${VMID}" --purge >/dev/null 2>&1 || true
  exit 1
fi

if [ "${DATA_GB}" != "0" ]; then
  qm set "${VMID}" --scsi1 "${STORAGE}:${DATA_GB}"
fi

# 参考 RR 的 smbios 标记，方便在群晖/日志里认出来
qm set "${VMID}" --smbios1 "uuid=$(cat /proc/sys/kernel/random/uuid),manufacturer=$(echo -n 'syno-arm-pack' | base64 -w0),product=$(echo -n 'PVE-arm64' | base64 -w0),base64=1"

echo
# 说明：--acpi 0 是必须的。群晖 rtd1619b 5.10 内核没有 CONFIG_ACPI，只能靠设备树启动；
# QEMU 一旦给虚拟机生成 ACPI 表，AAVMF(OVMF arm64) 就只提供 ACPI、不再把 QEMU 的设备树
# 放进 EFI 配置表，于是 GRUB/EFI stub 拿到的是空 DTB → 内核 panic "No interrupt controller found"。
# 关掉 ACPI 后 AAVMF 走 DT 模式，EFI stub 打印 "Using DTB from configuration table"。
echo "Created VMID=${VMID}."
echo "  引导盘 : scsi0 (syno-arm 引导镜像: ESP + GRUB + DSM 内核/initrd)"
echo "  数据盘 : scsi1 (${DATA_GB}G, virtio-scsi → DSM 里是内置盘位)"
echo "  串口   : serial0 socket → 用 'qm terminal ${VMID}' 看内核/initrd 日志（Ctrl+O 退出）"
echo "  启动   : qm start ${VMID}"
echo "首次进入安装流程后，用 Synology Assistant / find.synology.com 上传 DSM_DS423_90080.pat 安装到数据盘。"