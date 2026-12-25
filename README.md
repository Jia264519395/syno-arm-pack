# syno-arm-pack

群晖 DSM 的 **ARM 引导 / 移植工程（RR 式引导镜像）**：一套仓库、一套板卡配置、一套命令，同时支持 **arm64** 与 **arm32**。

- **arm64**：在 **Proxmox VE arm64 虚拟机**（QEMU `virt` + UEFI/AAVMF + virtio）里引导群晖 DSM 7.4.1（**DS423 / rtd1619b / Linux 5.10.55**）—— 当前主线，见下文。
- **arm32**：晶晨 **S805** 盒子（玩客云、赚钱宝二代）跑 DSM 7.4.1（**DS116 / DS216j / armada38x / Linux 3.10.108**）—— 内核已移植，并可打包 Amlogic USB Burning Tool 线刷包（玩客云 eMMC / 赚钱宝二代 NAND+eMMC）。
- 命名由来：本仓库从 [rk_syno_pack](https://github.com/931122/rk_syno_pack)（Rockchip arm64）的思路演化而来，并升级为"像 **RR（RedPill Recovery）** 一样的引导器项目"：
  一个可导入 PVE / 刷盘的**引导镜像** + GRUB 菜单 + 一条 `pve-arm64-vm.sh` 一键建 VM 命令。

> 状态：**arm64 主机侧已全部打通（PAT → initrd → 内核 → RR 式引导镜像），并在 x86 上用 QEMU TCG 实测通过：`--mode kernel` 与 `--mode uefi --no-acpi` 都从 GRUB/EFI stub 一路走到 DSM initrd `/init`（安装模式，virtio-scsi 盘 `sata1`、synobios 加载、SSDP 广播 DS423）**；PVE arm64 真机（`qm importdisk` + 上传 PAT 安装）待验收。arm32 处于"基线内核可编、meson8b 板级移植待做"。
> 里程碑与实测记录见 [docs/PROGRESS.md](docs/PROGRESS.md)。**尚未在真机/真 PVE 上验收，任何"已能启动"的结论以 docs 里的实测日志为准。**

## 目标一览

| 板卡 BOARD | 架构 | SoC / 平台 | DSM 身份 | 内核 | 引导方式 |
|---|---|---|---|---|---|
| `pve-arm64` | arm64 | QEMU `virt`（PVE arm64 虚拟机） | **DS423**（rtd1619b，4 盘位） | Synology **5.10.55** + virtio/virt 选项 | **RR 式引导镜像**：GPT → FAT32 ESP → `BOOTAA64.EFI`(GRUB arm64) → `/boot/Image` + `/boot/uInitrd` |
| `s805-onecloud` | arm32 | Amlogic S805（meson8b），玩客云 | DS116（armada38x，1 盘位） | Synology 3.10.108 + meson8b 移植（待做） | FAT32 + `boot.scr`（u-boot）+ uImage zImage/rd.bin + dtb |
| `s805-zqb2` | arm32 | Amlogic S805，赚钱宝二代 WS1508 | DS216J（armada38x，2 盘位） | 同上 | 同上 |

```bash
./build.sh boards
./build.sh status pve-arm64
```

---

## 快速开始：PVE arm64 虚拟机

### 1. 构建 RR 式引导镜像（x86 电脑上也能编，纯交叉编译）

```bash
# 依赖（Debian/Ubuntu）
sudo apt-get install -y build-essential bc bison flex libssl-dev libelf-dev \
  cpio xz-utils patch curl device-tree-compiler dosfstools mtools gdisk \
  grub-common gzip libsodium-dev libmsgpack-dev

# 一次性：下载 Synology rtd1619b 5.10.55 内核源码 + gcc12 aarch64 工具链（≈230MB）
./build.sh fetch pve-arm64

# ① 下载 DS423 PAT → 解包 → 修补 initrd → 重打包 rd.bin（裸 LZMA cpio）
./build.sh pat pve-arm64

# ② 编译 virtio 化内核（Image + 模块）
./build.sh kernel pve-arm64

# ③ 组装 GPT 引导镜像 → build/out/pve-arm64/ds423/syno-arm-pve-arm64-ds423.img.gz
./build.sh bootimg pve-arm64

# 或者一条龙
./build.sh all pve-arm64
```

产物（`build/out/pve-arm64/ds423/`）：

| 文件 | 说明 |
|---|---|
| `syno-arm-pve-arm64-ds423.img.gz` | **RR 式引导镜像**（160MiB GPT）：分区 1 = 128MiB FAT32 ESP（卷标 `SYNOARM`），内含 `EFI/BOOT/BOOTAA64.EFI`（GRUB arm64 standalone，内嵌 grub.cfg）、`/boot/Image`、`/boot/uInitrd`、`/boot/grub/grub.cfg` |
| `Image` / `uInitrd` / `grub.cfg` / `rd.bin` | 散装文件，便于手改或 `qemu -kernel/-initrd` 直启 |
| `*.sha256` | 校验值 |

### 2. 在 PVE arm64 宿主机上创建虚拟机

> 前提：宿主机是 **arm64 版 Proxmox VE**（PVE 9.2 for arm64 起官方支持；`uname -m` 必须是 `aarch64`，x86 的 PVE 只能跑 x86 虚拟机）。
> arm64 上 PVE 虚拟机只有 UEFI（OVMF/AAVMF），机型固定 `virt`，硬盘控制器用 **VirtIO SCSI**，网卡用 **VirtIO**，串口是 PL011。

```bash
# 在 PVE 宿主机上（把 img.gz 和本仓库拷过去）
scripts/pve-arm64-vm.sh --img syno-arm-pve-arm64-ds423.img.gz \
  --vmid 120 --storage local-lvm --bridge vmbr0 --cores 3 --memory 4096 --data 64

qm start 120
qm terminal 120      # 串口看内核/initrd 日志（Ctrl+O 退出）
```

脚本做的事与 `RROrg/rr` 的 `scripts/pve.sh` 对应：

| RR (x86) | 本仓库 (arm64) |
|---|---|
| `rr-<tag>.img.zip` | `syno-arm-pve-arm64-ds423.img.gz` |
| `qm create --machine q35 --bios ovmf ...` | `qm create --arch aarch64 --machine virt --bios ovmf ...` |
| 引导盘挂 sata0/usb/nvme，boot order 指它 | 引导盘 `qm importdisk` → `scsi0`，boot order=scsi0 |
| 数据盘 sata1 32G | 数据盘 `scsi1`（DS423 身份下每块 virtio-scsi 盘 = 一个内置盘位，最多 4 块） |
| 屏幕/串口 | `serial0 socket` + lxa0 PL011 → `qm terminal` 直接看 DSM 内核日志 |
| 启动后在 Assistant 里上传 PAT 安装 | 同样：进安装流程后 Synology Assistant / find.synology.com 上传 `DSM_DS423_90080.pat` |

> 脚本里的 `qm` 参数按 PVE arm64 文档写（`arch: aarch64`、`machine: virt`、`bios: ovmf`、`scsihw: virtio-scsi-pci`）。
> 本仓库的 CI 环境是 x86 虚拟机，**没有真 PVE arm64 宿主可跑**；脚本用 `--dry-run` 自检，真机验收请在 PVE arm64 上用 `qm config <vmid>` 核对。

### 3. 没有 PVE arm64 宿主，也想看它能不能引导？

x86 上可以用 QEMU **TCG** 软件模拟 `virt` 机器冒烟测试（很慢，但能看串口日志）：

```bash
scripts/qemu-arm64-test.sh --mode kernel   # 直接 -kernel Image -initrd uInitrd（最快看内核/initrd 走到哪）
scripts/qemu-arm64-test.sh --mode uefi     # 用 AAVMF 固件走 GPT 引导镜像（等价 PVE 的 UEFI 引导路径）
```

---

## arm64 适配要点（为什么是 DS423 / rtd1619b / 5.10.55）

| 项 | 值 | 说明 |
|---|---|---|
| DSM 版本 | 7.4.1-90080 | 当前最新 release；PAT：`DSM_DS423_90080.pat`（≈349MB） |
| DSM 平台 | `rtd1619b`（Realtek RTD1619B，ARMv8-A 64 位） | DSM 7.4 的 arm64 平台只有 `rtd1619b`(5.10.55)、`rtd1296`(4.4.302)、`armada37xx`(4.4.302)；取最新的 5.10.55 |
| 机型 | DS423（4 盘位） | `maxdisks=4`、`root=/dev/md0`；PAT `unique="synology_rtd1619b_ds423"` |
| 内核 | Synology GPL `linux-5.10.x.txz` + 官方 rtd1619b 产品配置 `synology/synoconfigs/rtd1619b` | 官方 PAT 内核 banner：`Linux version 5.10.55+ ... aarch64-unknown-linux-gnu-gcc (GCC) 12.2.0` |
| 模块 ABI | `vermagic=5.10.55+ SMP mod_unload aarch64` | 内核用 `CONFIG_LOCALVERSION="+"` 对齐；这样 PAT 里预编译的 `synobios.ko` / `syno_hddmon.ko` 才能照常加载 |
| 工具链 | Synology `rtd1619b-gcc1220_glibc236_armv8-GPL.txz` → `aarch64-unknown-linux-gnu-gcc 12.2.0` | 与官方内核同一个工具链 |
| initrd | PAT 里 `rd.bin` = 裸 **LZMA cpio**（7,360,512 字节，与 arm32 的 uImage 封装不同） | 重打包后 4,021,426 字节；内核必须开 `CONFIG_RD_LZMA`（官方 defconfig 默认没开，已加进我们的 `pve_arm64_dsm_defconfig`） |
| 内核改动 | 在官方产品配置 `synology/synoconfigs/rtd1619b` 上只加虚拟化相关开关（见 `kernel/configs/pve_arm64_dsm_defconfig`） | `PCI_HOST_GENERIC`、`SERIAL_AMBA_PL011(_CONSOLE)`、`VIRTIO_MENU` + `VIRTIO_PCI/MMIO/BLK/SCSI/NET/CONSOLE/BALLOON`、`SCSI_VIRTIO`、`HW_RANDOM_VIRTIO`、`RD_LZMA`；GIC/GICv3/PSCI/arch timer 官方配置本来就有 |
| 设备树 | 不需要自带 DTB | QEMU `virt` 自己生成 DT（经 AAVMF EFI 配置表 → GRUB → EFI stub，日志 `Using DTB from configuration table`）。**VM 必须关 ACPI**（PVE `--acpi 0` / QEMU `-no-acpi`）：内核没开 `CONFIG_ACPI`，而 AAVMF 在有 ACPI 表时不提供固件 DT → 空 DTB → `No interrupt controller found` |
| EFI stub | 内核需 `CONFIG_EFI=y` | Synology 产品配置默认关了它；不开则 GRUB arm64 报 `plain image kernel not supported - rebuild with CONFIG_(U)EFI_STUB` |
| 串口 | PL011 `ttyAMA0`（基址 `0x9000000`） | 启动参数 `console=ttyAMA0,115200n8 earlycon=pl011,0x9000000` |
| 启动参数 | `root=/dev/md0 rw netif_num=1 syno_hw_version=DS423 syno_fw_version=M.115 uio_pdrv_genirq.of_id=generic-uio vender_format_version=2 vendor_format_version=2 fw_devlink=permissive swiotlb=32768 coherent_pool=4M` | 与 rk_syno_pack 的 DS423 参数对齐，只把 console/earlycon 换成 virt 的 PL011 |

### 目录

```
build.sh                       入口 → scripts/build-main.sh
boards/
  pve-arm64.conf               arm64：PVE 虚拟机（virt/rtd1619b/DS423）
  s805-onecloud.conf           arm32：玩客云（meson8b/armada38x/DS116）
  s805-zqb2.conf               arm32：赚钱宝二代（meson8b/armada38x/DS216J）
scripts/
  build-main.sh                构建入口：boards/select/status/fetch/pat/kernel/bootimg(all)
  lib/board.sh                 板级配置加载（按 KERNEL_ARCH 分流 arm / arm64，工具链探测）
  common.sh                    PAT 解包 / initrd 修补重打包（uimage 与 lzma-cpio 两种）/ synoinfo
  fetch-sources.sh             按板卡下载 Synology 内核 + 工具链
  download_and_patch_pat.sh    PAT → 修补 initrd → rd.bin
  build-kernel.sh              内核编译（arm64: Image；arm32: zImage+uImage+dtb）
  pack-boot.sh                 BOOT_MODE=uboot → arm32 的 boot.scr + boot.img
  pack-pve-img.sh              BOOT_MODE=pve   → arm64 的 GPT+ESP+GRUB 引导镜像
  pve-arm64-vm.sh              PVE arm64 一键建虚拟机（qm，RR pve.sh 风格）
  qemu-arm64-test.sh           x86 上的 QEMU TCG 冒烟测试（kernel 直启 / UEFI 全链路）
patches/
  0000-pve-initrd-fixes.sh     arm64 VM 的 initrd 修补（webman reboot 强制重启等）
  0000-s805-initrd-fixes.sh    arm32 S805 的 initrd 修补（model.dtb 同步/重启补丁）
kernel/
  configs/pve_arm64_dsm_defconfig   rtd1619b 官方 defconfig + virtio 开关（savedefconfig 最小化）
  configs/                          arm32 的 s805_*_dsm_defconfig（待产出）
  dts/  patches/                    arm32 meson8b 移植用（待产出）
docs/
  PROGRESS.md                  里程碑 + 实测记录（含校验值）
  INSTALL-onecloud.md          玩客云安装草案（arm32）
  INSTALL-pve-arm64.md         PVE arm64 安装与排错
  ARCH-arm64.md                arm64 适配笔记（平台调研 / 启动链路 / 已知坑）
tools/SynoXtract/              PAT 解密解包（git submodule）
```

### 和 rk_syno_pack 的关系

- 沿用它的方法论：Synology GPL 内核做基线 + 官方 aarch64 工具链 + 同 vermagic 复用 PAT 预编译模块 + 修 PAT initrd + 打包引导镜像。
- 不同点：rk_syno_pack 面向 Rockchip 实机（extlinux + 自编 U-Boot）；本仓库面向 **PVE arm64 虚拟机**（UEFI/GRUB、virtio、无板级驱动，改的是内核配置而不是板级代码），并且与 **arm32 S805** 共用一套构建系统。

---

## arm32：Amlogic S805（玩客云 / 赚钱宝二代）

```bash
./build.sh status s805-zqb2
./build.sh pat s805-zqb2       # DS216J 的 uImage 封装 initrd（已验证）
./build.sh kernel s805-onecloud  # 基线 3.10.108 可编（vermagic 与 PAT 一致）；meson8b 板级移植待做
./build.sh bootimg s805-onecloud # boot.scr + boot.img(FAT32)，用占位内核冒烟通过
```

### USB Burning Tool 线刷包（可直接刷入）

| 设备 | 存储 | 线刷包 | 说明 |
|---|---|---|---|
| 玩客云 OneCloud（S805/1GB） | eMMC | `s805-onecloud-ds116-dsm.burn.img` | DS116，U-Boot + FAT32 引导分区（boot.scr/zImage/rd.bin/DTB） |
| 赚钱宝二代 WS1508（S805/512MB） | NAND | `s805-zqb2-nand-ds216j-dsm.burn.img` | DS216j，U-Boot 已把 NAND `nandargs` 改为 DSM 参数；boot 分区为 Android boot.img（uImage+裸 initrd+DTB） |
| 赚钱宝二代 WS1508（S805/512MB） | eMMC | `s805-zqb2-emmc-ds216j-dsm.burn.img` | DS216j，eMMC boot 分区为 FAT32（与玩客云同结构） |

下载：https://github.com/Jia264519395/syno-arm-pack/releases/tag/s805-dsm-v1

用法（Windows）：打开 **Amlogic USB Burning Tool** → 文件 → 导入烧录包 → 选对应 `.burn.img` → 校验通过后开始  
（需 **断电→按住复位键→USB 插入电脑** 进入烧录模式；玩客云/赚钱宝二代均使用双公头 USB 线接靠近网口的 USB 口）。  
刷完后把 **已安装 DSM 或待安装 DSM 的 USB 硬盘** 接到盒子 USB 口，上电即可由内置引导加载内核/initrd，DSM 系统盘走 USB 硬盘（安装时选 USB 硬盘，不使用 eMMC/NAND 作为系统盘）。

重新生成（可复现）：

```bash
./build.sh burn s805-onecloud    # → build/out/s805-onecloud/ds116/s805-onecloud-ds116-dsm.burn.img
./build.sh burn s805-zqb2        # → NAND + eMMC 两个 .burn.img（build/out/s805-zqb2/ds216j/）
```

打包脚本 `scripts/pack-burn-s805.sh`：下载并校验 `hzyitc/u-boot` 玩客云底包与 `hzyitc/AmlImg`；赚钱宝二代使用仓库内 `prebuilt/ws1508-uboot-dsm.burn.img`（基于 dann2333/ws1508-armbian U-Boot 重建，仅改 `nandargs` 为 `root=/dev/md0 rw netif_num=1 syno_hw_version=DS216J syno_fw_version=M.115 console=ttyS0,115200n8 mem=512M` 并补齐 GCC12 编译兼容）。线刷包均用 `AmlImg unpack` 回读校验过引导分区。

> 注意：线刷包内置的是**引导**（U-Boot + 内核 + initrd + DTB），不包含 DSM 系统本身；DSM 系统盘必须是 USB 硬盘。玩客云 DS116 / 赚钱宝二代 DS216j 均尚未真机验证启动，首次上机建议接 TTL（115200）看日志。

细节见 [docs/PROGRESS.md](docs/PROGRESS.md)、[docs/INSTALL-onecloud.md](docs/INSTALL-onecloud.md)、[docs/INSTALL-s805-burn.md](docs/INSTALL-s805-burn.md)。两者的差异（uImage 头、无 model.dtb、eMMC/USB 存储路线等）在文档里都有记录。
