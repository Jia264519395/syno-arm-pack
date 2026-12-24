# s805-syno-pack

把群晖 DSM 7.4（armada38x，Linux 3.10.108，ARMv7 32 位）移植到**晶晨 S805** 盒子（**玩客云 OneCloud**、**赚钱宝二代 WS1508**）的构建工具链。

本仓库是 [rk_syno_pack](https://github.com/931122/rk_syno_pack) 的 S805 分支思路移植：同样"编译定制内核 → 修补官方 PAT 里的 initrd → 打包启动介质"，但目标平台从 64 位 ARMv8（rk3399/rk3566/rk3568 + DS423）整体换成 32 位 ARMv7（Amlogic meson8b + armada38x DS116）。

> 状态：**骨架 + host 侧可构建阶段（未上真机）**。里程碑见 [docs/PROGRESS.md](docs/PROGRESS.md)。

## 目标板卡

| 板卡 | BOARD_ID | 硬件 | DSM 身份 | PAT |
|---|---|---|---|---|
| 玩客云 OneCloud / WS1608 | `s805-onecloud` | S805 / 1GB DDR3 / 8GB eMMC / RTL8211F 千兆 / 2×USB2.0 / HDMI / TF 槽 | DS116（1 盘位 1GB） | `DSM_DS116_90080.pat` |
| 赚钱宝二代 / 赚钱宝 Pro WS1508 | `s805-zqb2` | S805 / 512MB DDR3 / 32Gbit NAND（≈4GB，偏小）/ 100Mbps / 1×USB2.0 OTG / 无 HDMI / TTL 4 圆孔 | DS216J（2 盘位 512MB） | `DSM_DS216j_90080.pat` |

```bash
./build.sh boards
./build.sh pat s805-zqb2      # 或 select 后直接 ./build.sh pat
```

### 玩客云细节

| 项 | 玩客云 |
|---|---|
| SoC | Amlogic S805（meson8b），4×Cortex-A5 1.5GHz，ARMv7-A / NEON / VFPv4 |
| 内存 | 1GB DDR3 |
| 存储 | 8GB eMMC（板载）+ 2×USB 2.0 |
| 网络 | Realtek RTL8211F 千兆（RGMII） |
| 显示 | HDMI（DSM 当无头设备用） |
| 引导 | 厂商 u-boot（社区 hinas 底包可直接 `bootm` 引导 zImage+ramdisk） |

### 赚钱宝二代细节

- 与玩客云同一颗 S805，刷机方式一致（USB Burning Tool + 短接 USB OTG 口）；社区 Armbian 已验证可跑。
- 内存只有 512MB → 用 DS216j 身份更合适；内置 4GB NAND 装 DSM 偏小，**建议外挂 USB 盘装 DSM**。
- 百兆网口（RGMII 百兆 PHY），无 HDMI，调试靠板载 4 个圆孔 TTL（115200 8N1：空/G/TX/RX）。

## 目标 DSM 平台

| 项 | 值 |
|---|---|
| 机型 | DS116（armada38x，1 盘位，1GB RAM，与玩客云内存一致） |
| DSM | 7.4.1-90080（32 位 ARM 的最后一代 DSM，7.4 是终点） |
| PAT | `DSM_DS116_90080.pat`（321MB，内含 `zImage` 2.2MB、`rd.bin` 3.3MB、`uboot_DS116.bin`） |
| 内核 | Synology linux-3.10.108（`linux-3.10.x-bsp.txz`，armada38x 工具链 gcc 12.2） |
| 内核封装 | `zImage` 与 `rd.bin` 都是 **u-boot legacy uImage**（64 字节头 + LZMA cpio） |
| 盘位 | `maxdisks=1`，`internalportcfg=0x1`，`usbportcfg=0x30000`，无 `model.dtb` |

## 和 rk_syno_pack 的关键差异

| 维度 | rk_syno_pack | 本仓库（S805） |
|---|---|---|
| 架构 | ARMv8 64 位 | ARMv7 32 位（armhf） |
| 目标机型 | DS423（rtd1619b，5.10.55） | DS116（armada38x，3.10.108） |
| PAT 内核 | 5.10.x 自编 | 3.10.108，Synology BSP + meson8b 板级移植 |
| initrd 封装 | 纯 LZMA cpio | **uImage 包装**（需剥 64 字节头再解） |
| 盘位适配 | 改 `model.dtb` 造 SATA 槽位 | 无 `model.dtb`；eMMC 当系统盘、USB 盘当数据盘，靠 `synoinfo.conf` |
| 启动 | Rockchip `boot.img` / `update.img` | FAT32 引导分区 + `boot.scr`（u-boot autoscript）+ uImage |
| 模块 | 编译 `syno_hddmon.ko` | 保持内核版本号 `3.10.108` 与 Synology 预编译 `synobios.ko` 的 vermagic 一致 |

## 目录

```
build.sh                      入口
boards/s805-onecloud.conf     唯一板级配置（SOC=s805 → s805-onecloud）
scripts/
  build-main.sh               构建入口：boards/select/status/pat/kernel/bootimg/all
  lib/board.sh                板级配置加载（ARCH=arm、工具链探测、路径）
  common.sh                   PAT 下载/解包（uImage 感知）、initrd 修补/重打包、synoinfo 修补
  download_and_patch_pat.sh   下载 PAT → 解包 → 修补 → 产出 rd.bin
  patch-initrd-file.sh        直接修补已有 rd.bin（跳过下载）
  build-kernel.sh             编译 3.10.108 meson8b 内核 → uImage + dtb + 模块
  pack-boot.sh                组装引导分区（boot.scr/zImage/dtb/rd.bin）→ boot.img(FAT32)
patches/0000-s805-initrd-fixes.sh   initrd 运行时修补（overlay/同步钩子/重启补丁）
tools/SynoXtract/             PAT 解密解包（git submodule）
kernel/
  configs/                    s805_onecloud_dsm_defconfig
  dts/meson8b-onecloud-dsm.dts
  patches/                    meson8b 移植补丁系列
  README.md                   内核移植说明
docs/PROGRESS.md              里程碑与验证记录
docs/INSTALL-onecloud.md      真机刷写与安装步骤
```

## 快速开始

```bash
git submodule update --init --recursive

# 1) 取 PAT → 解包 → 修补 initrd（host 上即可跑）
./build.sh pat

# 2) 取内核源码与工具链（按脚本提示放置）
./build.sh fetch

# 3) 编译内核（需要 armada38x 工具链）
./build.sh kernel

# 4) 组装引导分区镜像
./build.sh bootimg
```

产物在 `build/out/s805-onecloud/ds116/`：`zImage`（uImage）、`meson8b-onecloud-dsm.dtb`、`rd.bin`、`boot.scr`、`boot.img`。