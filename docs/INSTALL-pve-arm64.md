# 在 Proxmox VE arm64 上安装群晖 DSM（DS423 / rtd1619b）—— pve-arm64 板卡

本页是 `pve-arm64` 板卡的使用说明：从零编出 RR 式引导镜像 → 在 **arm64 版 PVE** 上建虚拟机 →
看串口日志 → 走 DSM 安装。技术选型与内核/initrd 细节见 [ARCH-arm64.md](ARCH-arm64.md)。

> 前提：宿主机必须是 **aarch64 的 Proxmox VE**（PVE 9.2 for arm64 起官方支持，`uname -m` = `aarch64`）。
> x86 的 PVE 不能跑 arm64 虚拟机（KVM 不支持跨架构），x86 上只能用 QEMU TCG 做低速冒烟测试（见第 4 节）。
> **本仓库的 CI 环境是 x86 虚拟机，`qm` 建 VM 与真机启动尚未在 PVE arm64 上验收**，脚本参数按 PVE arm64 文档写，可用 `--dry-run` 先自检。

## 1. 在任意 x86/arm64 Linux 电脑上构建引导镜像

```bash
# 依赖（Debian/Ubuntu）
sudo apt-get install -y build-essential bc bison flex libssl-dev libelf-dev \
  cpio xz-utils patch curl device-tree-compiler dosfstools mtools gdisk \
  grub-common gzip libsodium-dev libmsgpack-dev

./build.sh fetch pve-arm64     # 下载 Synology rtd1619b 5.10.55 内核源码 + gcc12 aarch64 工具链
./build.sh pat   pve-arm64     # 下载 DS423 PAT → 解包 → 修补 initrd → rd.bin（裸 LZMA cpio）
./build.sh kernel pve-arm64    # 编译 virtio 化内核（Image + 模块），耗时较长
./build.sh bootimg pve-arm64   # 组装 GPT + FAT32 ESP + GRUB arm64 引导镜像
# 一条龙：./build.sh all pve-arm64
```

产物在 `build/out/pve-arm64/ds423/`：

| 文件 | 说明 |
|---|---|
| `syno-arm-pve-arm64-ds423.img.gz` | **要拷到 PVE 宿主机上的引导镜像**（160 MiB GPT，gzip） |
| `Image`、`uInitrd`、`grub.cfg`、`rd.bin` | 散装文件，便于调试或 `qemu -kernel/-initrd` 直启 |
| `*.sha256` | 校验值 |

`BOOTAA64.EFI` 用的是 Debian 的 `grub-efi-arm64-bin`（GRUB 2.12 arm64 模块）。如果宿主上还没有
`build/pve-arm64/grub-arm64/usr/lib/grub/arm64-efi`，`pack-pve-img.sh` 会提示/尝试下载（需要能访问 `deb.debian.org`）。
`grub-mkstandalone` 用宿主 `grub-common` 的即可（2.06 也能生成，实测可用）。

## 2. 在 PVE arm64 宿主机上建虚拟机

把仓库和 `syno-arm-pve-arm64-ds423.img.gz` 拷到 PVE arm64 节点（如 `/root/syno-arm-pack/`），以 root 运行：

```bash
# 先 dry-run 看它会执行哪些 qm 命令
scripts/pve-arm64-vm.sh --img syno-arm-pve-arm64-ds423.img.gz --vmid 120 \
  --storage local-lvm --bridge vmbr0 --cores 3 --memory 4096 --data 64 --dry-run

# 正式创建
scripts/pve-arm64-vm.sh --img syno-arm-pve-arm64-ds423.img.gz --vmid 120 \
  --storage local-lvm --bridge vmbr0 --cores 3 --memory 4096 --data 64

qm start 120
qm terminal 120      # 串口看内核 / initrd 日志（Ctrl+O 退出）
```

脚本参数：

| 参数 | 默认 | 说明 |
|---|---|---|
| `--img <path>` | 必填 | 引导镜像 `.img` 或 `.img.gz` |
| `--vmid <N>` | 当前最大 VMID + 1 | 虚拟机 ID |
| `--storage <name>` | `pvesm status` 里带 `images` 的 `local*` 存储 | 存放磁盘 |
| `--bridge <name>` | `/etc/network/interfaces` 里第一个 `vmbr` | 网桥 |
| `--name <name>` | `syno-dsm-arm64` | 虚拟机名 |
| `--cores <N>` / `--memory <MiB>` | 2 / 4096 | CPU 核数 / 内存 |
| `--data <GB>` | 64 | 数据盘大小（`0` = 不建数据盘） |
| `--onboot <0\|1>` | 1 | 开机自启 |
| `--dry-run` | — | 只打印命令 |

脚本实际执行的 `qm` 配置（与 `RROrg/rr` 的 `scripts/pve.sh` 对应）：

```
qm create <vmid> --name syno-dsm-arm64 --ostype l26 --arch aarch64 --machine virt --bios ovmf \
  --cpu host --sockets 1 --cores 3 --memory 4096 --scsihw virtio-scsi-pci \
  --efidisk0 <storage>:4,efitype=4m,pre-enrolled-keys=0 --acpi 0 \
  --net0 virtio,bridge=vmbr0 --serial0 socket --onboot 1
qm importdisk <vmid> <img> <storage> --format raw
qm set <vmid> --scsi0 <imported-disk> --boot order=scsi0
qm set <vmid> --scsi1 <storage>:64
qm set <vmid> --smbios1 uuid=...,manufacturer=...,product=...,base64=1
```

- **`--acpi 0` 必须保留**：群晖 rtd1619b 5.10 内核没有 `CONFIG_ACPI`，只能靠设备树启动。QEMU 一旦生成 ACPI 表，AAVMF 就不再通过 EFI 配置表提供 QEMU 的设备树 → EFI stub 得到空 DTB → 内核 `Kernel panic - not syncing: No interrupt controller found`。`--acpi 0` 后 AAVMF 走 DT 模式，日志里应出现 `EFI stub: Using DTB from configuration table`。
- `scsi0` = 引导盘（GPT → ESP → `BOOTAA64.EFI` → GRUB → `/boot/Image` + `/boot/uInitrd`），启动顺序 `order=scsi0`。
- `scsi1` = 数据盘（virtio-scsi）。DS423 身份下 `maxdisks=4`，每块 virtio-scsi 盘对应一个内置盘位，最多挂 4 块（`scsi1`–`scsi4`）。
- 串口 `serial0 socket` → DSM 内核日志直接出到 `qm terminal`（PL011 `ttyAMA0`，`earlycon=pl011,0x9000000`）。
- 注意：`--machine virt` 的机型名在不同 PVE 版本里可能是 `virt`；若 `qm create` 报 machine 不支持，用 `qm set <vmid> --machine virt` 或改 `--machine q35` 是**不行**的（arm64 无 q35）。

## 3. 首次启动会看到什么

GRUB 菜单（串口输出）：

```
*Synology DSM 7.4.1 (DS423) — pve-arm64
 Synology DSM DS423 — debug (loglevel=8, initcall_debug, serial)
 Reboot
 Power off
```

- 默认 3 秒后进第一项：加载 `/boot/Image`（5.10.55+）+ `/boot/uInitrd`（4 MB LZMA 修补版）。
- 内核起来后应看到 `EFI stub: Booting Linux Kernel...`、`EFI stub: Using DTB from configuration table`、`Booting Linux on physical CPU ...`、`Linux version 5.10.55+ ... #... SMP ... aarch64`、
  `Unpacking initramfs...`，然后是 DSM 的 `/init` 脚本输出（Synology 的 `linuxrc`）。
- 之后进入 **DSM 安装流程**：用 Synology Assistant 或 `find.synology.com` 找到 DS423，上传 `DSM_DS423_90080.pat`，
  安装目标选数据盘（`scsi1`）。PAT 可在构建机 `build/downloads/DSM_DS423_90080.pat` 找到。
- 第一次启动时如果启动盘也被当成一块盘，属正常；DSM 安装器只往你选的数据盘写。

## 4. 没有 PVE arm64 时的 x86 冒烟测试（QEMU TCG，很慢）

```bash
scripts/qemu-arm64-test.sh --mode kernel     # -kernel Image -initrd uInitrd 直启，最快看内核/initrd 日志
scripts/qemu-arm64-test.sh --mode uefi --no-acpi --img build/out/pve-arm64/ds423/syno-arm-pve-arm64-ds423.img.gz
                                             # AAVMF + GPT 引导镜像（DT 模式，等价 PVE 的 UEFI+acpi=0 引导链路）
scripts/qemu-arm64-test.sh --help            # 全部参数（--image/--initrd/--img/--timeout/--disk-gb/--mem/--smp/--no-acpi）
```

- 日志写在 `build/pve-arm64/test/{kernel,uefi}.log`（串口 PL011 原始输出，含 ANSI 转义，用 `strings`/`less -R` 看）。
- UEFI 模式依赖宿主有 `/usr/share/AAVMF/AAVMF_CODE.fd`、`AAVMF_VARS.fd`（包 `qemu-efi-aarch64`）以及 `qemu-system-aarch64`。
- TCG 下 DSM 内核启动可能要几十分钟；内存默认 2–4 GB、`--smp` 默认 2（TCG 多核更慢）。
- 磁盘用 **raw 稀疏文件**（`data.img`），并在 `-drive` 里加了 `file.locking=off`：某些网络/overlay 文件系统不支持 qcow2 的 fcntl 锁，会报 `Failed to get "resize" lock`。
- **UEFI 模式必须加 `--no-acpi`**：否则 AAVMF 只给 ACPI，EFI stub 拿到空 DTB，内核 panic（见第 5 节排错表）。

已实测到的程度（详见 PROGRESS.md 阶段 3）：

- [x] AAVMF → VirtIO SCSI 盘 → `BOOTAA64.EFI`（GRUB 2.12）→ 菜单显示、`search --label` 找到 ESP、能打开 `/boot/Image`
- [x] `--mode kernel` 真内核 + 修补 initrd 在 TCG 下走到 DSM `/init`（virtio-scsi 盘 `sata1`、synobios 加载、SSDP 广播），见 PROGRESS 里程碑 7
- [x] `--mode uefi --no-acpi`：GRUB → `EFI stub: Using DTB from configuration table` → 内核（无 ACPI 模式）
- [ ] DSM 安装器 / 进系统（需要 PVE arm64 真机或更长的 TCG 运行）

## 5. 排错

| 现象 | 原因 / 处理 |
|---|---|
| `qm terminal` 黑屏无输出 | 确认 `serial0` 存在（`qm config <vmid> \| grep serial`）；GRUB 菜单只在串口有输出的情况下才会显示，AAVMF 的 console 会走 PL011；如果屏幕正常但串口没输出，检查 bootargs `console=ttyAMA0,115200n8` |
| GRUB：`file '/boot/Image' not found` | grub.cfg 里的 `search --label --set=root SYNOARM` 没生效：确认 ESP 卷标是 `SYNOARM`（`mdir -i <img>@@1048576 ::/` 看卷标），或模块里缺 `search_label` |
| GRUB：`syntax error` / `Incorrect command` | grub.cfg 语法问题，宿主上 `grub-script-check build/out/pve-arm64/ds423/grub.cfg` 检查 |
| GRUB：`plain image kernel not supported` | 内核没带 EFI stub：确认 `.config` 里 `CONFIG_EFI=y`（arm64 默认 y；Synology 产品配置默认关了它）后重编 `Image`（应为 `MZ..` 开头、含 `EFI stub:` 字符串） |
| 内核 panic：`No interrupt controller found`，前面有 `EFI stub: Generating empty DTB` | VM 开着 ACPI，固件没把 QEMU 的 DTB 交给系统：PVE 里 `qm set <vmid> --acpi 0`，QEMU 测试加 `--no-acpi`；正确时应打印 `EFI stub: Using DTB from configuration table` |
| 内核起头就 `Kernel panic - not syncing: VFS: Unable to mount root fs` | 正常：DSM 的 `/init` 在 initrd 里接管流程；若连 `Unpacking initramfs` 都没出现，检查 `CONFIG_RD_LZMA` 是否编进去了（`grep RD_LZMA build/kernel-src/linux-5.10.x/.config`） |
| 内核加载 `synobios.ko` 报 `Invalid module format` / vermagic 不匹配 | 内核 release 必须是 `5.10.55+`：确认 `.config` 里 `CONFIG_LOCALVERSION="+"`（不是空） |
| PVE：`qm create` 报 machine/bios 不支持 | 确认宿主机是 aarch64 PVE 9.2+；`--bios ovmf` 在 arm64 上由 AAVMF 提供；`uname -m` 为 `x86_64` 时脚本只能 `--dry-run` |
| `qm importdisk` 报磁盘格式错误 | 脚本会自动解 `.img.gz`；手工做时先 `gzip -dc x.img.gz > x.img` 再 import |
| QEMU：`Failed to get "write"/"resize" lock` | 文件系统不支持 fcntl 锁；用 raw 稀疏盘（脚本已处理）或换本地 ext4 目录 |

## 6. 手工导入（不用脚本）

```bash
gzip -dc syno-arm-pve-arm64-ds423.img.gz > /var/tmp/syno-boot.img
qm create 120 --name syno-dsm-arm64 --ostype l26 --arch aarch64 --machine virt --bios ovmf \
  --cpu host --sockets 1 --cores 3 --memory 4096 --scsihw virtio-scsi-pci \
  --efidisk0 local-lvm:4,efitype=4m,pre-enrolled-keys=0 --acpi 0 \
  --net0 virtio,bridge=vmbr0 --serial0 socket --onboot 1
qm importdisk 120 /var/tmp/syno-boot.img local-lvm --format raw
qm set 120 --scsi0 local-lvm:vm-120-disk-1 --boot order=scsi0
qm set 120 --scsi1 local-lvm:64
qm start 120 && qm terminal 120
```

如果 importdisk 后的卷名不是 `vm-120-disk-1`，以 `qm importdisk` 输出里单引号中的名字为准。