# 进度记录 / PROGRESS

> 关键进展都会在这里记一行，并同步推送 GitHub。
> 当前环境：构建机（Linux x86_64），**尚未上玩客云真机**。真机项标注 `[待真机]`。

## 阶段 0 — 调研结论（2026-12-25）

- 目标平台锁定：**armada38x / DS116 / DSM 7.4.1-90080 / Linux 3.10.108 / ARMv7**。
  - 32 位 ARM 在 DSM 7.4 只剩 `armada38x`、`alpine`、`alpine4k`、`monaco`，全部是 Linux 3.10.108；
    `armada37xx` 等是 ARMv8 64 位，S805（Cortex-A5，ARMv7-A）跑不了。
  - DSM 7.4 是 32 位 ARM 的终点版本（官方 release notes）。
- 下载并验证了 `DSM_DS116_90080.pat`（321,773,802 字节，7.4.1-90080）：
  - `VERSION`：`unique="synology_armada38x_ds116"`，`productversion="7.4.1"`，`buildnumber="90080"`。
  - `zImage`：2,247,104 字节，u-boot legacy uImage，`Linux-3.10.108, Linux/ARM`。
  - `rd.bin`：3,381,022 字节，u-boot legacy uImage（Load 0x08000000），LZMA cpio。
  - PAT 里还有 `uboot_DS116.bin`（983,040 字节，Marvell 平台 u-boot，不可用于 Amlogic）。
- DS116 initrd 的结构与 rk_syno_pack 的 DS423 不同：
  - **没有 `etc/model.dtb`**（`SupportPortMappingV2` 关闭），盘位只靠 `synoinfo.conf`：
    `maxdisks="1"`、`internalportcfg="0x1"`、`usbportcfg="0x30000"`、`platform_name="armada38x"`。
  - initrd 内 `/lib/modules` 只有 15 个 armada38x 模块（`ehci-orion.ko`、`synobios.ko`、`usb-storage.ko`…）。
  - `/init` → busybox，busybox 内建 inittab 会执行 `/bin/ash /linuxrc.syno`；`/linuxrc.syno` → `/linuxrc.syno.impl`；
    挂 rootfs 的判断锚点在 `if [ -f ${Mnt}/.noroot ]; then`（第 937 行）。
  - webman `reboot.cgi` 第 37 行是 `\treboot`（会被 `reboot -f` 替换）。
- Synology armada38x GPL 内核源码：`linux-3.10.x-bsp.txz`（82.7MB，解压 618MB），
  配置在 `synoconfigs/armada38x`（105KB 完整 `.config`，含 `CONFIG_SYNO_*`），源码里**没有** meson/amlogic 代码。
- 官方工具链：`armada38x-gcc1220_glibc236_hard-GPL.txz`（100MB，`arm-unknown-linux-gnueabi-gcc` 12.2.0）。

## 阶段 1 — 仓库骨架 + PAT/initrd 流水线（已验证）

- 新建仓库结构：`build.sh`、`boards/s805-onecloud.conf`、`scripts/*`、`patches/0000-s805-initrd-fixes.sh`。
- `./build.sh status` 正常打印生效配置（DS116/7.4.1/PAT URL/工具链/串口 ttyAML0）。
- `./build.sh pat` 在 DS116 7.4.1 PAT 上跑通全链路：
  1. SynoXtract 从子模块源码编译（g++ + libsodium + msgpack）；
  2. 提取 `rd.bin`/`zImage`/`VERSION`，剥离 64 字节 uImage 头 → `lzma -dc | cpio -idm` 解包 initrd；
  3. 修补 `synoinfo.conf`（maxdisks/internalportcfg/usbportcfg/关 LED 调光）；
  4. 执行 `patches/0000-s805-initrd-fixes.sh`：安装 `s805_sync_model_dtb.sh` 钩子（`linuxrc.syno.impl` 第 937 行前）、
     `reboot.cgi` 改 `/sbin/reboot -f`；
  5. `cpio | lzma -9` 重打包 + `mkimage -T ramdisk -a 0x08000000` 包成 uImage。
- 产出验证：
  - `rd.bin` 3,377,237 字节；`dumpimage -l` 显示 `ARM Linux RAMDisk Image`，Image Name `synology_armada38x_ds116 90080`。
  - 二次解包确认：`s805_sync_model_dtb.sh` 已安装、钩子在 `linuxrc.syno.impl:937`、`reboot.cgi:37` 已改为 `/sbin/reboot -f`。
  - sha256：`435dac621c854b9d6b1a62f7fe0047896fad4cf6aee9b24fb0298e31e0840901`

## 阶段 1.5 — 新增板卡：赚钱宝二代 WS1508（`s805-zqb2`）

- 硬件：S805 / 512MB DDR3 / 32Gbit NAND（≈4GB）/ 100Mbps 网口 / 1×USB2.0 OTG / 无 HDMI；板载 4 圆孔 TTL（115200 8N1）。
- 板级配置 `boards/s805-zqb2.conf`：DSM 身份 **DS216J**（armada38x，2 盘位，512MB，DSM 7.4 仍支持），
  `maxdisks=2`、`internalportcfg=0x3`、`usbportcfg=0x30000`，DTB 名 `meson8b-ws1508-dsm.dtb`。
- `common.sh` 增加 `pat_model_name()`：DS216J → `DSM_DS216j_90080.pat`（官方文件名 j 小写，大写会 404）。
- `./build.sh pat s805-zqb2` 已跑通：
  - PAT `DSM_DS216j_90080.pat`（7.4.1-90080，322MB）→ rd.bin 原始 3,379,835 字节 → 修补后 3,380,685 字节；
  - `dumpimage -l`：`ARM Linux RAMDisk Image`，Image Name `synology_armada38x_ds216j 90080`；
  - 修补后 `synoinfo.conf`：`maxdisks="2" internalportcfg="0x3" usbportcfg="0x30000"`；
  - sha256：`d60b06c0ae3936bd1d6268392d53761931d0c3f491f2506d2cc07f7c63b6ac84`

## 阶段 2 — 内核（进行中）

- 已下载并解压 Synology `linux-3.10.x-bsp` + `armada38x` 工具链到 `build/`（不入库，`./build.sh fetch` 可复现）。
- 基线编译（Synology `synoconfigs/armada38x` 原样配置）踩到两个坑，已在 `scripts/build-kernel.sh` 修掉：
  1. gcc 12 + 老内核 dtc：`scripts/dtc/dtc-lexer.lex.o` 报 `yylloc multiple definition` → 加 `HOSTCFLAGS="-Wall -fcommon"`。
  2. `No rule to make target 'signing_key', needed by 'signing_key.x509'`：Synology 配置 `CONFIG_MODULE_SIG=y`，
     签名密钥 `/lnxscripts/config/signing_key` 不随 GPL 包发布 → 构建时 `scripts/config --disable MODULE_SIG` 等
     （官方配置 `MODULE_SIG_FORCE` 本来就是关的，预编译 `synobios.ko` 照样能加载）。
  - 工具链：Synology `arm-unknown-linux-gnueabi-gcc` 12.2.0 可正常编译 ARMv7 内核。
- **基线编译成功（2026-12-25，Synology `synoconfigs/armada38x` 原样配置 + gcc 12.2.0，2 核约 40 分钟）**：
  - 产出 `arch/arm/boot/zImage`：2,243,728 字节（官方 PAT 里 zImage 载荷 2,247,040 字节，差 0.15%，可复现）；
  - 产出 193 个 `.ko` 模块；
  - **vermagic 对比**：自编模块 `3.10.108 SMP mod_unload ARMv7 p2v8` 与 PAT 里预编译 `synobios.ko` 的
    `3.10.108 SMP mod_unload ARMv7 p2v8` **完全一致** → 后续 meson8b 移植保持同配置即可继续复用官方预编译模块。
- `[待做]` meson8b 板级移植：
  - 参考树已克隆：Hardkernel `odroidc-3.10.y`（S805/ODROID-C1，Amlogic 3.10 BSP 布局）：
    `arch/arm/mach-meson8b/`（95 文件）、`drivers/amlogic/{ethernet,mmc,pinctrl,usb,uart,early_init,…}`（56 个子目录）；
  - 玩客云硬件参考：`meson8b-onecloud.dts`（coolsnowwolf/lede，主线内核风格）：
    eMMC=SDHC(sdxc_c 引脚 8 线, BOOT_9 复位)、TF=SDIO(sd_b 引脚)、网卡=ethmac RGMII-rxid + RTL8211F、
    LED=GPIOAO_2/3/4、按键=GPIOAO_5、串口=uart_AO(GPIOAO_0/1)。
- `[待做]` `kernel/configs/s805_onecloud_dsm_defconfig` + `s805_zqb2_dsm_defconfig`、`kernel/dts/*.dts`。
- `[待真机]` u-boot 侧：社区 hinas 底包 `boot.scr` 引导（`load mmc 0:1` + `bootm`）实测。
---

# 阶段 3 — 统一工程 + arm64 PVE 虚拟机（2026-12-25）

## 里程碑 4：一个仓库同时装 arm32 + arm64（RR 式引导）

- 仓库 `s805-syno-pack` → 改名 **`syno-arm-pack`**（GitHub 自动 301 重定向旧地址），定位升级为"群晖 DSM 的 ARM 引导/移植工程"。
- `scripts/lib/board.sh` 按 `KERNEL_ARCH` 分流：
  - `arm`  → `KERNEL_TARGET=zImage`、`INITRD_FORMAT=uimage`、`BOOT_MODE=uboot`、`INITRD_PATCH_SCRIPT=patches/0000-s805-initrd-fixes.sh`
  - `arm64` → `KERNEL_TARGET=Image`、`INITRD_FORMAT=lzma-cpio`、`BOOT_MODE=pve`、`INITRD_PATCH_SCRIPT=patches/0000-pve-initrd-fixes.sh`
- `common.sh`：`pack_dir_to_rd` 支持 uImage / 裸 LZMA cpio 两种封装；`patch_synoinfo` 在 `SYNO_MAX_DISKS` 为空时保留 PAT 官方盘位；initrd 修补脚本改为按板卡配置调用。
- `build-kernel.sh` / `fetch-sources.sh` / `download_and_patch_pat.sh` 全部按板卡/架构参数化；CLI 仍是一套 `./build.sh <cmd> <board>`。
- 新板卡 `boards/pve-arm64.conf`（arm64，DS423 / rtd1619b / 5.10.55 / BOOT_MODE=pve）。
- 新增 `scripts/pack-pve-img.sh`（GPT + FAT32 ESP + GRUB arm64 standalone → `.img.gz`）、`scripts/pve-arm64-vm.sh`（`qm` 一键建 VM）、`scripts/qemu-arm64-test.sh`（x86 上 QEMU TCG 冒烟）、`patches/0000-pve-initrd-fixes.sh`。

## 里程碑 5：arm64 物料（全部已验证可解包）

| 物料 | 来源 | 结果 |
|---|---|---|
| DS423 PAT | `https://global.synologydownload.com/download/DSM/release/7.4.1/90080/DSM_DS423_90080.pat` | 349,436,983 字节；`VERSION`: `unique="synology_rtd1619b_ds423"`，`productversion="7.4.1"`，`base="90080"` |
| PAT 内容 | SynoXtract `-l` | `zImage` 4,946,004（**LZMA 压缩的 arm64 Image**，解压后 17,129,470 字节 `Linux kernel ARM64 boot executable Image`）、`rd.bin` 7,360,512（裸 LZMA cpio）、`hda1.tgz` 196MB（DSM 系统根）、`packages/*.spk`、`indexdb.txz` 等 |
| 官方内核 banner | `strings vmlinux` | `Linux version 5.10.55+ (root@build5) (aarch64-unknown-linux-gnu-gcc (GCC) 12.2.0, GNU ld (GNU Binutils) 2.38) #90080 SMP Wed Jul 22 00:08:48 CST 2026` |
| initrd 预编译模块 | `rd.bin` → `/usr/lib/modules/` | `synobios.ko`（vermagic `5.10.55+ SMP mod_unload aarch64`）、`syno_hddmon.ko`、`synofsbd.ko`、`synorbd.ko`、`grace.ko`、`r8168.ko`、`dwc3*.ko`、`xhci-*.ko`、`usb-storage` 等 30 个 |
| initrd synoinfo | `etc.defaults/synoinfo.conf` | `maxdisks="4"`、`platform_name="rtd1619b"`、`unique="synology_rtd1619b_ds423"` |
| 内核源码 | `.../GPL Source/7.4-90080/rtd1619b/linux-5.10.x.txz`（125,494,060 字节） | 解压 1.1GB；无 `synoconfigs/`，官方配置是 `arch/arm64/configs/rtd161xxb_nas_spi_defconfig`（460 行 savedefconfig 风格） |
| 工具链 | `.../toolchain/7.4-90080/Realtek RTD16xxb Linux 5.10.55/rtd1619b-gcc1220_glibc236_armv8-GPL.txz`（113,140,660 字节） | `build/toolchain/aarch64-unknown-linux-gnu/bin/aarch64-unknown-linux-gnu-gcc 12.2.0` |

### arm64 PAT → initrd 流水线（`./build.sh pat pve-arm64` 已跑通）

- rd.bin 是**裸 LZMA cpio**（不是 arm32 那种 uImage），`xz -dc --format=lzma | cpio -idm` 解出 605 个文件/目录，`init`/`linuxrc` 是指向 busybox 的符号链接，`linuxrc.syno` 调 `linuxrc.syno.impl`。
- 修补（`patches/0000-pve-initrd-fixes.sh`）：webman `reboot.cgi` 的 `reboot` → `/sbin/reboot -f`；synoinfo 关 LED 亮度/行为（`support_led_brightness_adjustment="no"`、`support_led_behavior_v2="no"`）；盘位保持官方 `maxdisks=4`。
- 重打包（`lzma -9`）：7,360,512 → **4,021,426 字节**；`build/out/pve-arm64/ds423/rd.bin` sha256 `6dfacc3e7ef7d2ad77d88ed2dd4691c2141e30224d0ef86114880a184ca3adbc`；二次解包 605 项一致。

### arm64 内核配置（`kernel/configs/pve_arm64_dsm_defconfig`，422 行 savedefconfig）

在 `rtd161xxb_nas_spi_defconfig` 基础上只加虚拟化相关项（其余 3755 项配置保持官方值）：

- `CONFIG_LOCALVERSION="+"` → 内核 release 对齐官方的 **`5.10.55+`**（预编译 `synobios.ko` vermagic `5.10.55+ SMP mod_unload aarch64`）。
- `CONFIG_PCI_HOST_GENERIC=y`、`CONFIG_SERIAL_AMBA_PL011=y` + `SERIAL_AMBA_PL011_CONSOLE=y`。
- `CONFIG_VIRTIO_MENU=y` + `VIRTIO_PCI/MMIO/BLK/SCSI/NET/CONSOLE/BALLOON/RNG`、`SCSI_LOWLEVEL=y`（否则 `SCSI_VIRTIO` 被 menu 藏起来）、`HW_RANDOM=y`、`VIRTIO_INPUT=m`。
- `CONFIG_RD_LZMA=y`：官方 defconfig 只有 `RD_GZIP=y`（`RD_LZMA` 未开），而 PAT 的 rd.bin 是 LZMA → 必须开，否则内核拒收 initrd。
- 官方配置本就有的：`ARM_GIC=y`、`ARM_GIC_V3=y`、`ARM_PSCI_FW=y`、`ARM_ARCH_TIMER=y`、`ARM_AMBA=y`、`PCI=y`、`PCI_MSI=y`、`SCSI=y`、`BLK_DEV_SD=y`、`EXT4_FS=y`、`ACPI` 未开（纯 DT 启动，正合 QEMU virt）。
- arm64 不需要 `ARCH_VIRT`（arm64 没有这个平台符号，virt 走通用 GIC/PSCI/PL011 驱动 + DT）。

## 里程碑 6：arm64 内核编译成功（官方 rtd1619b 产品配置 + virtio + EFI stub）

配置基线从 `arch/arm64/configs/rtd161xxb_nas_spi_defconfig`（缺 `SYNO_FEATURES`，链接报 `__arm64_sys_syno_*` 未定义）
切换为官方产品配置 **`synology/synoconfigs/rtd1619b`**（6045 行），改动见 `docs/ARCH-arm64.md` 第 6 节：

- 加：`LOCALVERSION="+"`、`PCI_HOST_GENERIC=y`、`SERIAL_AMBA_PL011(_CONSOLE)=y`、`VIRTIO_PCI/MMIO/BLK/NET/CONSOLE/BALLOON/INPUT`、`HW_RANDOM_VIRTIO`、`SCSI_VIRTIO`、**`CONFIG_EFI=y`**（arm64 默认 y，产品配置里是 not set）。
- 关：`MODULE_SIG`（`synology/certs/signing_key.pem` 不在 GPL 包内）、`SYSTEM_TRUSTED_KEYS`、`DEBUG_INFO`/`DEBUG_INFO_BTF`（无 pahole；2 核 4GB 构建机省时间/内存）。
- 内核补丁 `kernel/patches/arm64/0001-sd-syno-virtio-scsi-boot-slot-fallback.patch`：`SYNO_VIRTIO_SCSI_DEVICE=y` 时 `drivers/scsi/sd.c` 引用了只在 KVMX64 平台才定义的 `CONFIG_SYNO_KVMX64_PCI_SLOT_BOOT`；非 KVM 平台补 `#define ... 0xff`，让 virtio-scsi 盘归类为 `SYNO_DISK_VIRTIO_SCSI`（命名 `sata1..`），不会误判成 SYNOBOOT。
- `CONFIG_EFI=y` 让 Image 带 PE/COFF EFI stub 头——否则 GRUB arm64 的 `linux` 命令报 `plain image kernel not supported - rebuild with CONFIG_(U)EFI_STUB`（先编出的无 EFI 版本在 UEFI 实测验到了这个错）。
- 最终 `kernel/configs/pve_arm64_dsm_defconfig` 为 624 行 savedefconfig；round-trip `olddefconfig` 与工作 `.config` 逐项一致。
- 内核 banner：`Linux version 5.10.55+ (...) (aarch64-unknown-linux-gnu-gcc (GCC) 12.2.0, GNU ld (GNU Binutils) 2.38) #2 SMP`（开 EFI 后变为 #3，Image 14,258,688 B，sha256 `1eab7566fdb3bddfecb16c5fca3840c685f0b48a56c12c28c7405124b1f3d0d0`，`MZ..` 开头、含 `EFI stub:` 字符串）；269 个 `.ko`；自编模块 `vermagic=5.10.55+ SMP mod_unload aarch64`，与 PAT 的 `synobios.ko` 一致（里程碑 7 首次成功日志记录时用的是无 EFI stub 的 `#2` Image 14,057,480 B / sha256 `ff96976b...`）。

## 里程碑 7：QEMU TCG（x86 宿主）kernel 模式冒烟 —— 走到 DSM 安装模式

`scripts/qemu-arm64-test.sh --mode kernel --timeout 600`（QEMU 6.2 TCG，2 vCPU / 2 GB，virtio-scsi 40G 数据盘 + virtio-net user）。
日志留存：`build/pve-arm64/test/kernel-mode-success.log`（TCG 很慢，下表是 guest 内秒数）：

| guest 时间 | 现象 |
|---|---|
| 0.0s | `Linux version 5.10.55+ ... #2 SMP`；cmdline `root=/dev/md0 rw netif_num=1 syno_hw_version=DS423 ... console=ttyAMA0,115200n8 earlycon=pl011,0x9000000` |
| 2.1s | `Trying to unpack rootfs image as initramfs...`（`unlzma` 解 LZMA cpio；解压期间出现 soft lockup 警告，是 TCG 太慢，非死锁） |
| 181s | `rtk_bootstatus_init` 一次 oops（Realtek 私有寄存器在 QEMU virt 不存在；非致命，内核继续） |
| 297s | `scsi host0: Virtio SCSI HBA` |
| 314s | `sd 0:0:0:0: [sata1] 83886080 512-byte logical blocks (42.9 GB)` → `Attached SCSI disk`（virtio-scsi 盘 = 内置盘位 `sata1`） |
| 318s | `Run /init as init process`（DSM initrd 的 `/init` 接管） |
| 330s | `ds423_synobios: loading out-of-tree module taints kernel`、`synobios open /dev/ttyS1 success`、`synobios: load, major number 201` → 预编译 `synobios.ko` 在自编内核上加载成功 |
| 340s+ | `eth0` DHCP 10.0.2.15；`minissdpd`、`reg_ssdp_service 10.0.2.15 0000387b860d 7.4-90080 synology_rtd1619b_ds423 eth0`（find.synology.com 可发现 DS423） |
| 390s | scemd 调 `SetDiskLedStatusByTrigDiskSyno` → `ledtrig_syno_disk_led_on` 空指针 oops（QEMU virt 无 LED 设备；scemd 崩，系统继续） |
| 413s | `syno_hddmon` 加载 `[FAILED]`（未打印原因，待查） |
| 418–423s | 无 `/dev/md0`（未装 DSM）→ `The system is going down NOW!` → `reboot: Restarting system`（预期：没装系统时 initrd 退出重启） |

结论：arm64 主线在 QEMU virt 上 **内核、LZMA initrd、virtio-scsi/virtio-net、synobios、DSM initrd `/init` 全部跑通**，停在“未安装 DSM”的安装模式。
剩余：UEFI 模式（GRUB 引导镜像）实测、PVE arm64 真机（导入镜像 + 上传 PAT 安装）、`syno_hddmon` 加载失败原因、LED oops 静默化。

## 里程碑 8：RR 式引导镜像 UEFI 全链路实测通过（QEMU TCG + AAVMF）

最终产物（`build/out/pve-arm64/ds423/`）：

| 文件 | 大小 | sha256 |
|---|---|---|
| `Image`（5.10.55+ `#3 SMP`，PE/COFF EFI stub） | 14,258,688 B | `1eab7566fdb3bddfecb16c5fca3840c685f0b48a56c12c28c7405124b1f3d0d0` |
| `uInitrd`（= 修补后的 rd.bin，裸 LZMA cpio） | 4,021,426 B | `6dfacc3e7ef7d2ad77d88ed2dd4691c2141e30224d0ef86114880a184ca3adbc` |
| `syno-arm-pve-arm64-ds423.img.gz`（160 MiB GPT，解压后 ESP=128 MiB 卷标 SYNOARM） | 12,421,966 B | `451a815d07899216a25f53f08029d64816035fe7e15a48ed835304655719da2f` |
| `kernel-out/modules/*.ko` | 269 个 | — |

命令：`scripts/qemu-arm64-test.sh --mode uefi --no-acpi --img build/out/pve-arm64/ds423/syno-arm-pve-arm64-ds423.img.gz --timeout 800`
日志留存：`build/pve-arm64/test/uefi-mode-success.log`（另 `uefi-dt-120s.log` 为早期 120s 截断，`kernel-mode-success.log` 为里程碑 7）

| guest 时间 | 现象 |
|---|---|
| — | AAVMF → VirtIO SCSI 盘（boot0）→ `BOOTAA64.EFI` GRUB 2.12 菜单 `*Synology DSM 7.4.1 (DS423) — pve-arm64` → `Loading Synology DSM DS423 kernel...` |
| — | `EFI stub: Booting Linux Kernel...` → **`EFI stub: Using DTB from configuration table`** → `EFI stub: Loaded initrd from LINUX_EFI_INITRD_MEDIA_GUID device path` → `EFI stub: Exiting boot services and installing virtual address map...` |
| 0.0s | `Linux version 5.10.55+ ... #3 SMP`（DT 正常，GIC/PL011/PCI 全部就绪） |
| 432s / 449s | `scsi host0: Virtio SCSI HBA`（数据盘）/ `scsi host1: Virtio SCSI HBA`（引导盘 boot0） |
| 452s | `sd 0:0:0:0: [sata1] Attached SCSI disk`（数据盘 = 内置盘位 `sata1`） |
| 457s | `Run /init as init process`（DSM initrd 接管） |
| 472s | `ds423_synobios: loading out-of-tree module taints kernel`、`synobios: load, major number 201` |
| 480s+ | `eth0` 10.0.2.15；`minissdpd` + `reg_ssdp_service 10.0.2.15 ... synology_rtd1619b_ds423 eth0`（SSDP 广播 DS423） |
| 564s | `syno_hddmon` `[FAILED]`（与 kernel 模式一致，待查） |
| 568–573s | 无 `/dev/md0`（未安装 DSM）→ `The system is going down NOW!` → `reboot: Restarting system`（预期） |

UEFI 链路踩的两个坑（都已修，细节见 `docs/ARCH-arm64.md`）：

1. **Image 必须带 EFI stub（`CONFIG_EFI=y`）**：否则 GRUB arm64 `linux` 命令报
   `plain image kernel not supported - rebuild with CONFIG_(U)EFI_STUB`（用产品配置原始值编译的 `#2` Image 实测复现）。
2. **VM 必须关 ACPI（DT 模式）**：默认 ACPI 模式下 EFI stub 打印 `EFI stub: Generating empty DTB` → 内核
   `Kernel panic - not syncing: No interrupt controller found`（AAVMF 走 ACPI 时不会把 QEMU 的 DTB 放进 EFI 配置表）。
   QEMU 加 `-no-acpi`（`qemu-arm64-test.sh --no-acpi`），PVE 设 `--acpi 0`（`pve-arm64-vm.sh` 的 `qm create` 已加 `--acpi 0`）；
   此时 EFI stub 打印 `Using DTB from configuration table`，内核直接用 QEMU 按 VM 配置生成的 DT（CPU/内存/GIC/PL011/PCI ECAM）。

结论：**“RR 式”单引导镜像（GPT+ESP+GRUB 菜单）+ 一键 PVE 建 VM 脚本**已具备在 PVE arm64 上导入启动的全部条件；
本环境（x86）无法跑 PVE arm64 真机，`qm` 建 VM 与真实安装 DSM 仍需在 PVE arm64 上验收。已知小问题：`rtk_bootstatus_init` 启动 oops（Realtek 私有寄存器，非致命）、`scemd` 调 LED 触发的 `ledtrig_syno_disk_led_on` 空指针 oops（QEMU 无 LED 设备，非致命）、`syno_hddmon` 加载失败（原因待查）。


## 里程碑 9：S805 玩客云 meson8b 内核编译打通 + boot.img 重新打包

产物（`build/out/s805-onecloud/ds116/`）：

| 文件 | 大小 | 说明 |
|---|---|---|
| `zImage` | 5,057,488 B | Synology 3.10.108 + meson8b BSP 原始 zImage |
| `zImage.uImage` | 5,057,552 B | u-boot legacy uImage（load/entry 0x01008000） |
| `meson8b_onecloud.dtb` | 20,307 B | 玩客云设备树（含标准 memory/reg） |
| `boot.scr` | 892 B | 启动脚本 uImage |
| `boot.img` | 64 MiB | FAT32 引导分区镜像（BOOTDISK，含以上 4 项 + rd.bin） |
| `rd.bin` | 3,377,237 B | DS116 修补版 initrd（uImage） |

- 内核：`linux-3.10.108` + odroidc meson8b BSP，配置 `kernel/configs/s805_onecloud_dsm_defconfig`，
  DTS `kernel/dts/meson8b_onecloud.dts`；适配与修复细节见 `docs/KERNEL-s805.md`。
- 打包工具：`tools/mkuimage.py`（纯 Python 生成 uImage）、`tools/mkfat32.py`（生成带 LFN 的 FAT32 引导镜像）。
- 状态：**尚未真机/串口验证**；赚钱宝二代（WS1508）待补 NAND/PHY DTS 与镜像。
