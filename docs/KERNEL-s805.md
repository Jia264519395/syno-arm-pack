# S805（meson8b）DSM 内核移植说明

## 源码基线

- Synology GPL 树：`linux-3.10.x-bsp`（3.10.108，armada38x 配置基线）
- 板级 BSP：Hardkernel odroidc 3.10.107 的 Amlogic meson8b 部分
  - `arch/arm/mach-meson8b/`、`arch/arm/plat-meson/`
  - `drivers/amlogic/`（只保留启动/存储/网络/USB/I2C/SPI/RTC/GPIO/PINCTRL 等基础驱动）
  - `include/linux/amlogic/`、`include/linux/mmc/` 等配套头文件
- 配置：`kernel/configs/s805_onecloud_dsm_defconfig`
- 设备树：`kernel/dts/meson8b_onecloud.dts`（mainline 硬件信息 + odroidc BSP 绑定）

## 关键适配点

1. **内存**：Synology 的 `drivers/of/fdt.c` 只认标准 `memory/reg`，原 odroidc 设备树使用
   `aml_reserved_start/end + phys_offset + linux,total-memory` 自定义属性。S805 玩客云 DTS 已补
   `reg = <0x00200000 0x3fe00000>`（1GB 内存，phys offset 0x00200000），并提供空的
   `aml_reserved_start/end` 以免 `meson_map_board_io()` 做越界 ioremap。
2. **console**：Amlogic 3.10 BSP 串口驱动注册为 `ttyS0`（uart_ao），启动参数 `console=ttyS0,115200n8`。
3. **mmc**：odroidc 的 `aml_sdhc_m8`/`aml_sdio` 依赖带 `mmc_claim`/`host_rescan_disable` 的
   MMC core；已用 odroidc 的 `drivers/mmc/core` 与 `include/linux/mmc/*.h` 替换 Synology 版本，
   并补回 `mmc_capacity()`。
4. **多媒体/Android 依赖裁剪**：禁用/移除 Amlogic 视频、音频、HDMI、deinterlace、ppmgr、thermal 等
   依赖 Android BSP 的驱动；`USB_GADGET` 关闭以避免与 `dwc_otg` 的 UDC 符号冲突。
5. **编译修复**：
   - `dcache.h`：`dentry_cmp` 改为始终 extern 声明（匹配 `SYNO_FS_CASELESS_STAT` 下的非 static inline 定义）
   - `synotify_user.c` / `fs.h`：`kuid_t` 改用 `uid_eq(..., GLOBAL_ROOT_UID)`
   - ext4：`ialloc.c` 的 64 位除法改走 `do_div()`，`ioctl.c` 的 u64 `get_user` 改 `copy_from_user`
     （GCC 12 不再提供 `__aeabi_uldivmod` / 原配置下 `get_user_bad` 无法链接）
   - 链接桩：`syno_scsi_disk_ready_check()`、`SYNOMTDModifyFisInfo()` 返回弱桩
     （对应 Synology 平台驱动不在 meson8b 平台编译范围）
   - `scu_enable()` 在 `mach-meson8b/smp.c` 内本地实现（未启用 HAVE_ARM_SCU）
6. **编译链**：Synology armada38x 工具链 `arm-unknown-linux-gnueabi-gcc 12.2`，`HOSTCFLAGS="-Wall -fcommon"`；
   zImage 压缩为 LZO，可用仓库自带的 `tools/mkuimage.py` 生成 uImage（无 mkimage 的环境也能打包）。

## 引导布局（玩客云 / DS116）

- uImage 装载/入口：`0x01008000`；DTB：`0x01f00000`；rd.bin（DS116 修补版）：`0x08000000`
- 启动脚本 `boot.cmd` 通过 FAT32 引导分区 `mmc 0:1` 加载 `ZIMAGE`、`RD.BIN`、`MESON8B.DTB`
  （8.3 短名；FAT32 镜像同时带 VFAT LFN 原名），随后 `bootm ${kaddr} ${raddr} ${faddr}`
- 产物：`build/out/s805-onecloud/ds116/boot.img`（64MiB FAT32，含 boot.scr + zImage uImage + rd.bin + dtb）

## 状态

- 已产出可加载的 zImage（5,057,488 B）、uImage、meson8b_onecloud.dtb（20,307 B）与 64MiB boot.img。
- **尚未在玩客云真机/串口验证**；首次启动请接 TTL（115200 8N1）观察是否进入 initrd。
- 赚钱宝二代（WS1508）沿用同一 meson8b 内核，需另做 NAND/PHY 设备树与启动镜像。
