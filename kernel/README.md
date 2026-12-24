# 内核移植说明（Synology linux-3.10.108 → Amlogic meson8b）

## 为什么是 3.10.108

DSM 7.4（32 位 ARM 最后一代）里所有 ARMv7 平台（`armada38x` `alpine` `alpine4k` `monaco`）的内核都是
**Linux 3.10.108**。S805 是 ARMv7-A（Cortex-A5 ×4），跑不了 ARMv8 的 `armada37xx/rtd1296/rtd1619b` 内核，
所以基线只能是 Synology 的 3.10.108。

- 源码：`Synology NAS GPL Source 7.4-90080/armada38x/linux-3.10.x-bsp.txz`（由 `./build.sh fetch` 下载）
- 基线配置：`synoconfigs/armada38x`（完整 `.config`，Synology ARMADA38X 平台，含 `CONFIG_SYNO_*`）
- 工具链：`armada38x-gcc1220_glibc236_hard-GPL.txz`（gcc 12.2.0，`arm-unknown-linux-gnueabi-`）

## 版本号必须保持 3.10.108

PAT 的 `rd.bin` 里带了一堆**预编译**的 Synology 模块（`synobios.ko`、`usb-storage.ko`、`ehci-hcd.ko`…），
DSM rootfs 里还有更多。它们靠 vermagic（`3.10.108 ...`）和内核符号表匹配，所以：

- `CONFIG_LOCALVERSION=""`（不追加 `-s805` 之类后缀）
- 编译完用 `modinfo synobios.ko`（从 PAT rd 里取）核对 vermagic 与 `uname -r` 一致

## 需要合并的 meson8b 支持

Synology 的 3.10 树里**没有任何 Amlogic 代码**，需要把 Amlogic 3.10 BSP 的 meson8b 部分移植进来。
参考树：<https://github.com/hardkernel/linux> 分支 `odroidc-3.10.y`（ODROID-C1，也是 S805/meson8b）。

| 模块 | 参考位置（odroidc-3.10.y） | 说明 |
|---|---|---|
| 板级 | `arch/arm/mach-meson/` | meson8b 板文件、irq、smp、pm |
| 设备树 | `arch/arm/boot/dts/meson8b*.dts*` | 以 odroidc 的 meson8b dtsi 为底，按 `meson8b-onecloud.dts`（coolsnowwolf/lede）改玩客云的 eMMC/PHY/LED |
| 时钟 | `drivers/amlogic/clk/` 或 `drivers/clk/meson/` | meson8b clk 树（含 clk81、cpu clk） |
| PINCTRL | `drivers/pinctrl/meson/` | 引脚复用（eMMC、RGMII、UART） |
| MMC | `drivers/mmc/host/meson-mx-sdhc*` / `dw_mmc*` | S805 的 SDHC（eMMC 在 SDHC 1？需对照 dts） |
| 以太网 | `drivers/net/ethernet/stmmac/dwmac-meson8b.c` | RTL8211F RGMII，stmmac |
| USB | `drivers/usb/host/dwc2`（dwc_otg） | 2×USB2.0 host |
| 串口 | `drivers/tty/serial/meson_uart.c` | 控制台 ttyAML0 |
| 中断/定时器 | `arch/arm/mach-meson/`、`drivers/clocksource/meson*` | GIC + meson timer |

## 配置

`kernel/configs/s805_onecloud_dsm_defconfig` 在 `synoconfigs/armada38x` 基础上：
- 关掉 `ARCH_MVEBU` / `SYNO_LSP_ARMADA*` 相关但保留 `CONFIG_SYNO_*` 通用项
- 打开 meson8b 的 `ARCH_MESON`、MMC、STMMAC、USB、串口
- 把 eMMC、stmmac、dwc2、串口尽可能编成 **built-in**（initrd 早期就要用）

> 当前 `kernel/configs/` 里还没有最终 defconfig；`build-kernel.sh` 在找不到时会自动回退到
> `synoconfigs/armada38x`（仅基线验证用）。

## 验证状态（2026-12-25）

- [x] 基线配置 `synoconfigs/armada38x` 用 Synology gcc 12.2 能编通（需 `HOSTCFLAGS="-Wall -fcommon"`）
- [ ] meson8b 板级/驱动合并
- [ ] `s805_onecloud_dsm_defconfig` + `meson8b-onecloud-dsm.dts` 产出可启动 zImage
- [ ] 与 PAT 预编译 `synobios.ko` vermagic 对上 `[待真机]`