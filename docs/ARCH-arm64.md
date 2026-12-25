# arm64 适配笔记（PVE arm64 虚拟机 / DS423 / rtd1619b / Linux 5.10.55）

本文记录 `pve-arm64` 板卡的技术选型、启动链路与踩过的坑。所有结论都对应仓库里实际跑过的命令，
实测状态以 [PROGRESS.md](PROGRESS.md) 的“阶段 3”为准。

## 1. 为什么是这台“机器”

| 维度 | 选择 | 原因 |
|---|---|---|
| 宿主机 | **Proxmox VE 9.2 for arm64** | 2026-08 官方发布 arm64 版 PVE；只有 `aarch64` 节点能 KVM 跑 aarch64 虚拟机，x86 的 PVE 不行（只能 QEMU TCG） |
| 机型 | QEMU `virt` | PVE arm64 虚拟机固定 `virt`，UEFI（OVMF/AAVMF）引导，没有 SeaBIOS |
| 硬盘 | VirtIO SCSI（`virtio-scsi-pci`） | PVE arm64 默认 `scsihw: virtio-scsi-pci`；驱动走 `CONFIG_SCSI_VIRTIO` |
| 网卡 | VirtIO net（`virtio-net-pci`） | 驱动 `CONFIG_VIRTIO_NET` |
| 串口 | PL011 `ttyAMA0`（`0x9000000`） | QEMU virt 的标准串口，PVE 里映射到 `serial0 socket` → `qm terminal` |
| 固件 | AAVMF（OVMF arm64） | QEMU 自己生成 DT，通过 EFI 配置表交给 GRUB，再交给内核；**不需要自带 DTB** |

## 2. 为什么是 DS423 / rtd1619b / DSM 7.4.1-90080

DSM 7.4.1-90080 的 arm64 平台只有三个：

| 平台 | 内核 | 备注 |
|---|---|---|
| **rtd1619b** | **5.10.55** | Realtek RTD1619B，最新的 arm64 BSP —— 选它 |
| rtd1296 | 4.4.302 | 老树 |
| armada37xx | 4.4.302 | 老树 |

选 rtd1619b 的另一个原因：`rk_syno_pack`（Rockchip RK3566/RK3588 的群晖移植）也是在 7.4-90080 的
rtd1619b 平台上做的 DS423 身份，启动参数、synoinfo、模块 ABI 都有现成参照。

- PAT：`DSM_DS423_90080.pat`（349,436,983 字节），`VERSION` 里 `unique="synology_rtd1619b_ds423"`、`productversion="7.4.1"`、`base="90080"`。
- `maxdisks="4"`、`platform_name="rtd1619b"`、`root=/dev/md0`。
- 官方内核 banner：`Linux version 5.10.55+ (root@build5) (aarch64-unknown-linux-gnu-gcc (GCC) 12.2.0, GNU ld (GNU Binutils) 2.38) #90080 SMP Wed Jul 22 00:08:48 CST 2026`。

## 3. 物料与工具链

| 物料 | 地址 | 体积 |
|---|---|---|
| 内核源码（GPL） | `https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/rtd1619b/linux-5.10.x.txz` | 125,494,060 B，解压 1.1 GB |
| 工具链（GPL） | `https://global.synologydownload.com/download/ToolChain/toolchain/7.4-90080/Realtek%20RTD16xxb%20Linux%205.10.55/rtd1619b-gcc1220_glibc236_armv8-GPL.txz` | 113,140,660 B，`aarch64-unknown-linux-gnu-gcc 12.2.0` |
| PAT | `https://global.synologydownload.com/download/DSM/release/7.4.1/90080/DSM_DS423_90080.pat` | 349,436,983 B |

`./build.sh fetch pve-arm64` 下载前两者到 `build/downloads/` 并解压到 `build/kernel-src/linux-5.10.x`、
`build/toolchain/aarch64-unknown-linux-gnu`；PAT 由 `./build.sh pat pve-arm64` 自动下载（缓存在 `build/downloads/`）。

## 4. PAT 里的东西

用 `build/tools/synoxtract` 解开 PAT 后：

| 文件 | 大小 | 说明 |
|---|---|---|
| `zImage` | 4,946,004 | **LZMA 压缩的 arm64 `Image`**，解开 17,129,470 B（`Linux kernel ARM64 boot executable Image`）。不是 uImage，没有 uImage 头 |
| `rd.bin` | 7,360,512 | **裸 LZMA cpio**（`xz -dc --format=lzma` 后直接是 cpio），解出 605 个文件/目录；`init`/`linuxrc` 是 busybox 的符号链接 |
| `VERSION` | — | `unique="synology_rtd1619b_ds423"` 等 |
| `hda1.tgz` | ~196 MB | DSM 系统分区（安装时用，仓库流水线暂不处理） |

initrd 里与虚拟机相关的预编译模块（`/usr/lib/modules/`，vermagic 都是 `5.10.55+ SMP mod_unload aarch64`）：

- `synobios.ko`、`syno_hddmon.ko`、`synofsbd.ko`、`synorbd.ko`、`grace.ko`
- `r8168.ko`（实体网卡；VM 里用 virtio_net，不走它）
- `dwc3*.ko`、`xhci-*.ko`、`usb-storage` 等

**为什么要对齐 vermagic**：内核用 `CONFIG_LOCALVERSION="+"`，编出来的 release 就是 `5.10.55+`，
和官方 PAT 里所有预编译 `.ko` 的 vermagic 一致，可以原样加载 `synobios.ko` 等，不需要重编这些闭源模块。

> 注意：initrd 解压时 `xz -dc --format=lzma rd.bin` 尾部可能报 `Compressed data is corrupt` 警告，
> 但 cpio 内容完整、条目数一致，是 PAT 原包 LZMA 流尾部的填充问题，不影响修补和重打包。

## 5. initrd 修补（`patches/0000-pve-initrd-fixes.sh`）

`./build.sh pat pve-arm64` 做三件事：

1. 解包 `rd.bin`（裸 LZMA cpio）。
2. 打补丁：
   - `usr/syno/webman/.../reboot.cgi` 里的 `reboot` → `/sbin/reboot -f`（虚拟机里没有实体电源键，普通 reboot 可能卡在关机流程）。
   - `etc.defaults/synoinfo.conf`：`support_led_brightness_adjustment="no"`、`support_led_behavior_v2="no"`（VM 没有 LED 控制器，避免启动脚本找不到设备报错）。
3. 用 `lzma -9` 重新打包：7,360,512 → 4,021,426 字节。

`SYNO_MAX_DISKS` 留空 → 保留 PAT 官方的 DS423 盘位配置（`maxdisks=4`、`internalportcfg` 原样）。

## 6. 内核配置（`kernel/configs/pve_arm64_dsm_defconfig`）

**基线是官方 rtd1619b 产品配置 `synology/synoconfigs/rtd1619b`（6045 行，Synology 实际编译官方内核用的配置）**，
不是 `arch/arm64/configs/rtd161xxb_nas_spi_defconfig`。

> 踩坑记录：一开始拿 `arch/arm64/configs/rtd161xxb_nas_spi_defconfig` 当基线，能编到链接阶段才报错
> `undefined reference to __arm64_sys_syno_utime / syno_stat / syno_archive_bit ...`：
> 那份 defconfig 只是"裸 Linux"底子，`CONFIG_SYNO_FEATURES` 没开（`synology/synoconfigs/Kconfig` 里所有 `SYNO_*`
> 都包在 `if SYNO_FEATURES` 里），而 Synology 的 arm64 系统调用表 `arch/arm64/kernel/sys.c` 无条件引用了
> `__arm64_sys_syno_*` 符号。官方产品配置里 `CONFIG_SYNO_FEATURES=y`、`CONFIG_SYNO_SYSTEM_CALL=y`、
> 乃至 `CONFIG_RD_LZMA=y` 都是现成的，直接用它当基线即可。

在官方产品配置上只做这些改动（`scripts/config` 修改 → `make olddefconfig` → `make savedefconfig` 得 626 行最小差异版）：

| 开关 | 作用 / 坑 |
|---|---|
| `CONFIG_LOCALVERSION="+"` | 官方产品配置是 `""`；改成 `+` 对齐官方内核 release **`5.10.55+`**，预编译 `synobios.ko` 等 vermagic 才匹配 |
| **`CONFIG_EFI=y`**（arm64 默认 y，产品配置是 `# CONFIG_EFI is not set`） | 打开后 `EFI_STUB/EFI_GENERIC_STUB/EFI_ARMSTUB_DTB_LOADER/EFI_GENERIC_STUB_INITRD_CMDLINE_LOADER` 自动选中，`Image` 开头变成 PE/COFF 的 `MZ..` 并带 `EFI stub:` 代码。**GRUB arm64 的 `linux` 命令只认带 EFI stub 的 Image**，否则报 `plain image kernel not supported - rebuild with CONFIG_(U)EFI_STUB` |
| `CONFIG_MODULE_SIG` **关闭**（连带 `MODULE_SIG_ALL`） | 官方配置 `MODULE_SIG=y`、`MODULE_SIG_KEY="synology/certs/signing_key.pem"`，而 GPL 源码包里 `synology/certs/` 是空的（私钥只在官方构建系统里），不关会在签名模块时报错；`MODULE_SIG_FORCE` 本来就是关的，预编译 `synobios.ko` 照样能加载 |
| `CONFIG_SYSTEM_TRUSTED_KEYS=""`、`CONFIG_SYSTEM_REVOCATION_KEYS=""` | 官方指向 `synology/certs/trusted_certificates.pem`，同样不存在 |
| `CONFIG_DEBUG_INFO=n`、`CONFIG_DEBUG_INFO_BTF=n` | 官方产品配置开了 `DEBUG_INFO=y` + `DEBUG_INFO_BTF=y`（需要 pahole/libelf，且 2 核 4GB 机器上链接带调试信息的 vmlinux 又慢又容易 OOM）；只影响调试符号，不影响功能 |
| 内核补丁（`kernel/patches/arm64/`） | `0001-sd-syno-virtio-scsi-boot-slot-fallback.patch`：修 `sd.c` 在 `SYNO_VIRTIO_SCSI_DEVICE=y` 下引用未定义的 `CONFIG_SYNO_KVMX64_PCI_SLOT_BOOT` |
| `CONFIG_PCI_HOST_GENERIC=y` | QEMU virt 的 `pci-host-ecam-generic`，virtio-pci 挂在它下面（官方产品配置没开） |
| `CONFIG_SERIAL_AMBA_PL011=y` + `SERIAL_AMBA_PL011_CONSOLE=y` | `ttyAMA0` 串口 / `earlycon=pl011,0x9000000`（官方产品配置是 `# ... is not set`） |
| `CONFIG_VIRTIO_MENU=y`（已有）、`VIRTIO_PCI=y`、`VIRTIO_MMIO=y`、`VIRTIO_BLK=y`、`VIRTIO_NET=y`、`VIRTIO_CONSOLE=y`、`VIRTIO_BALLOON=y`、`HW_RANDOM=y`+`HW_RANDOM_VIRTIO=y`、`VIRTIO_INPUT=m` | 虚拟磁盘、网卡、控制台、气球、随机数；产品配置里只有 `VIRTIO_MENU=y`，其余都是 `not set` |
| `CONFIG_SCSI_LOWLEVEL=y`（已有）+ `CONFIG_SCSI_VIRTIO=y` | **符号名是 `SCSI_VIRTIO` 不是 `VIRTIO_SCSI`**；它藏在 `if SCSI_LOWLEVEL && SCSI` 里 |
| 官方产品配置本来就有的 | `CONFIG_RD_LZMA=y`、`CONFIG_BLK_DEV_INITRD=y`、`CONFIG_ARM_GIC=y`、`ARM_GIC_V3=y`、`ARM_PSCI_FW=y`、`ARM_ARCH_TIMER=y`、`ARM_AMBA=y`、`PCI=y`、`PCI_MSI=y`、`SCSI=y`、`BLK_DEV_SD=y`、`EXT4_FS=y`、`BTRFS_FS=y`、Synology 全套 `SYNO_*` 特性 |

round-trip 已校验：`savedefconfig` 的 626 行 defconfig 经 `olddefconfig` 展开后与 6045 行产品配置逐项一致（`diff` 为空）。

确认过 **arm64 没有 `ARCH_VIRT` 符号**（Synology 5.10 树的 `Kconfig.platforms` 里没有），
QEMU virt 靠通用的 GIC/PSCI/arch timer/PL011 驱动 + 设备树工作，不需要额外平台选项，也不需要自带 DTB。

编译命令（`./build.sh kernel pve-arm64` 内部就是它）：

```bash
export CROSS_COMPILE=$PWD/build/toolchain/aarch64-unknown-linux-gnu/bin/aarch64-unknown-linux-gnu-
cd build/kernel-src/linux-5.10.x
cp $OLDPWD/kernel/configs/pve_arm64_dsm_defconfig .config
yes "" | make ARCH=arm64 CROSS_COMPILE=$CROSS_COMPILE olddefconfig
make ARCH=arm64 CROSS_COMPILE=$CROSS_COMPILE HOSTCFLAGS="-Wall -fcommon" -j$(nproc) Image modules
```

产物：`build/pve-arm64/ds423/kernel-out/arch/arm64/boot/Image` 与同目录 `modules/`；
`build-kernel.sh` 会复制到 `build/pve-arm64/ds423/Image`（见 `docs/INSTALL-pve-arm64.md`）。

> 踩过的坑：`make olddefconfig` 报 `compiler ... not found` 都是 `CROSS_COMPILE` 用了相对路径造成的，必须写绝对路径。

## 7. 启动链路（RR 式引导镜像）

```
PVE arm64 虚拟机（arch aarch64 / machine virt / bios ovmf）
  └─ AAVMF 固件（/usr/share/AAVMF/AAVMF_CODE.fd + VARS）
       └─ NVRAM 里的启动项指向 VirtIO SCSI 盘的 ESP 分区
            └─ GPT 分区 1：128 MiB FAT32（卷标 SYNOARM），EFI/BOOT/BOOTAA64.EFI
                 └─ GRUB 2.12 arm64 standalone（内嵌 grub.cfg，菜单：正常启动 / debug / Reboot / Power off）
                      ├─ search --label --set=root SYNOARM
                      ├─ linux /boot/Image <bootargs>
                      └─ initrd /boot/uInitrd
                           └─ DSM 内核 5.10.55+（Image，带 EFI stub）→ 解 LZMA initrd → /init
```

`scripts/pack-pve-img.sh` 的产物（`build/out/pve-arm64/ds423/`）：

- `syno-arm-pve-arm64-ds423.img.gz`（160 MiB GPT，gzip 后约 7–40 MB 取决于内核体积）
- ESP 里：`/EFI/BOOT/BOOTAA64.EFI`、`/boot/Image`、`/boot/uInitrd`、`/boot/grub/grub.cfg`
- 散装：`Image`、`uInitrd`、`grub.cfg`、`*.sha256`

### 内核编译/链接的两个坑（补丁与配置已处理）

1. **`undefined reference to __arm64_sys_syno_*`**：基线不能用 `rtd161xxb_nas_spi_defconfig`（见上文），要用官方产品配置。
2. **`drivers/scsi/sd.c` 编译失败** `‘CONFIG_SYNO_KVMX64_PCI_SLOT_BOOT’ undeclared`：打开 `SCSI_VIRTIO` 后 `SYNO_VIRTIO_SCSI_DEVICE=y`（默认 y），它引用只对 KVMX64 平台定义的 `SYNO_KVMX64_PCI_SLOT_BOOT`。补丁 `kernel/patches/arm64/0001-sd-syno-virtio-scsi-boot-slot-fallback.patch` 在非 KVM 平台补 `#define CONFIG_SYNO_KVMX64_PCI_SLOT_BOOT 0xff`（永远匹配不到 PCI slot）→ virtio-scsi 盘归类为 `SYNO_DISK_VIRTIO_SCSI` 并命名成 `sata1..`（实测日志 `sd 0:0:0:0: [sata1] Attached SCSI disk`），不会误判成 SYNOBOOT。

### GRUB / UEFI 的四个坑（已在脚本里修掉）

1. **standalone EFI 的默认 root 是 `(memdisk)`**：`grub-mkstandalone` 把 `grub.cfg` 内嵌在 memdisk 里，
   `$root` 默认就是 `(memdisk)`，直接 `linux /boot/Image` 会报 `file '/boot/Image' not found`。
   解决：grub.cfg 里先 `search --no-floppy --label --set=root SYNOARM`，找不到再 `set root=(hd0,gpt1)`；
   `--modules` 里要加 `search_label`（或 `search_fs_uuid`）。
2. **GRUB 脚本语法**：GRUB 的 `[ ... ]` / `||` 组合容易报 `syntax error` / `Incorrect command`，
   用 `if test -z "$root"; then ... fi` 这种最朴素的写法，并用宿主上的 `grub-script-check grub.cfg` 校验。
3. **内核必须有 EFI stub**（`CONFIG_EFI=y`，见上）：没有时 GRUB 报 `plain image kernel not supported`。
4. **虚拟机必须关 ACPI（DT 模式）**：rtd1619b 内核没开 `CONFIG_ACPI`，只能靠设备树。QEMU 只要给 VM 生成了
   ACPI 表，AAVMF 就只把 ACPI 交给系统、**不**把 QEMU 的 DTB 放进 EFI 配置表；GRUB 找不到固件 FDT，EFI stub
   打印 `EFI stub: Generating empty DTB` → 内核 `Kernel panic - not syncing: No interrupt controller found`。
   QEMU 加 `-no-acpi`（测试脚本 `--no-acpi`；PVE 里 `qm set <vmid> --acpi 0`，`pve-arm64-vm.sh` 已带）后，
   AAVMF 走 DT 模式，EFI stub 打印 `EFI stub: Using DTB from configuration table`，内核拿到 QEMU 生成的完整 DT
   （CPU/内存/GIC/PL011/PCI ECAM 全在，跟 VM 配置走，无需自带 dtb）。

### GRUB 模块从哪来

- 宿主（Ubuntu amd64）只有 GRUB 2.06 的 `grub-mkimage`/`grub-mkstandalone`，没有 arm64-efi 模块目录。
- 从 Debian 取 `grub-efi-arm64-bin_2.12-9+deb13u4_arm64.deb`（`http://deb.debian.org/debian/pool/main/g/grub2/`），
  解压到 `build/pve-arm64/grub-arm64/`，模块目录是 `.../usr/lib/grub/arm64-efi`（233 个文件）。
- 用宿主 2.06 的 `grub-mkstandalone` + Debian 2.12 的 arm64-efi 模块能正常生成 PE32+ EFI，
  在 AAVMF 下实测显示 `GNU GRUB version 2.12-9+deb13u4` 菜单、能读 ESP 上的 `/boot/Image`（已用占位内核验证到这一步）。

## 8. 启动参数

与 `rk_syno_pack` 的 DS423 参数对齐，只把 console/earlycon 换成 QEMU virt 的 PL011：

```
root=/dev/md0 rw netif_num=1 syno_hw_version=DS423 syno_fw_version=M.115
uio_pdrv_genirq.of_id=generic-uio vender_format_version=2 vendor_format_version=2
fw_devlink=permissive swiotlb=32768 coherent_pool=4M
console=ttyAMA0,115200n8 earlycon=pl011,0x9000000
```

debug 菜单项额外加 `loglevel=8 ignore_loglevel initcall_debug`。

## 9. 已知未验证 / 待办

- [x] PAT → initrd 修补 → 重打包 rd.bin（宿主侧，已验证）
- [x] 内核配置切到官方 rtd1619b 产品配置（`synology/synoconfigs/rtd1619b`）+ virtio/PL011/PCI_HOST_GENERIC，`SYNO_SYSTEM_CALL` 等符号齐全
- [x] GRUB arm64 standalone EFI 在 AAVMF + virtio-scsi 盘上启动并显示菜单、读到 `/boot/Image`（占位内核验证）
- [x] 自编内核在 QEMU TCG `--mode kernel` 下走到 DSM `/init`（安装模式，SSDP 广播 DS423），见 PROGRESS 里程碑 7
- [x] GRUB arm64 → EFI stub → 内核（`--mode uefi --no-acpi`，`Using DTB from configuration table`）
- [ ] 在真正的 PVE arm64 宿主机上跑 `scripts/pve-arm64-vm.sh` 建 VM、`qm start` + `qm terminal` 看日志
- [ ] DSM 安装流程（Synology Assistant / find.synology.com 上传 `DSM_DS423_90080.pat` 到 virtio-scsi 数据盘）—— 需要 virtio-scsi 盘被 DSM 安装器识别成内置盘位
- [ ] `synobios.ko` 在 QEMU virt 上是否报错（没有实体硬件监控，可能出现 I2C/GPIO 探测告警）