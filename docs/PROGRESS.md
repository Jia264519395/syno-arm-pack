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