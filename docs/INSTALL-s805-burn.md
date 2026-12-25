# S805 线刷包使用说明（玩客云 / 赚钱宝二代）

这三个 `.burn.img` 都是 **Amlogic USB Burning Tool** 直接导入的整包：包含 U-Boot + 引导分区（内核 uImage、修补后的 DSM initrd、DTB）。
**不含 DSM 系统盘**；DSM 7.4.1 系统盘请使用 USB 硬盘（安装 ESXi/裸机群晖引导逻辑相同：内置存储只做引导，USB 硬盘做系统盘）。

## 1. 下载

https://github.com/Jia264519395/syno-arm-pack/releases/tag/s805-dsm-v1

| 文件 | 设备 | 内部存储 | 机型 |
|---|---|---|---|
| `s805-onecloud-ds116-dsm.burn.img` | 玩客云 OneCloud (S805/1GB) | eMMC | DS116 |
| `s805-zqb2-nand-ds216j-dsm.burn.img` | 赚钱宝二代 WS1508 (S805/512MB) | NAND | DS216j |
| `s805-zqb2-emmc-ds216j-dsm.burn.img` | 赚钱宝二代 WS1508 (S805/512MB) | eMMC | DS216j |

赚钱宝二代按内部存储选包：**拆机看主板/NAND 芯片，原版多为 NAND**；eMMC 版用 eMMC 包。

## 2. 刷入（Windows）

1. 安装并打开 **Amlogic USB Burning Tool**（建议 2.2.x）。
2. 菜单「文件 → 导入烧录包」，选择对应 `.burn.img`（约 66MB；NAND 版约 9.4MB）。
3. 勾选「擦除 flash」「擦除 bootloader」（首次刷机建议），先点「开始」。
4. 盒子断电，用双公头 USB 线接盒子靠近网口的 USB 口到电脑，**按住复位键再通电**，待工具识别进入刷写；进度 100% 后自动重启/手动断电重启。
5. 刷完后拔掉 USB 线，接上 **USB 硬盘**（已装 DSM 或准备安装 DSM），上电。

玩客云 U-Boot 启动顺序 USB → SD → eMMC，每个阶段找 FAT 分区上的 `boot.scr`；赚钱宝二代 U-Boot 启动顺序 USB → SD → eMMC → NAND，NAND 版本通过 `nandargs` + `imgread kernel boot` 读取 Android boot.img。

## 3. 引导参数

- 玩客云 DS116：`root=/dev/md0 rw netif_num=1 syno_hw_version=DS116 syno_fw_version=M.115 console=ttyS0,115200n8 mem=1G`
- 赚钱宝二代 DS216j：`root=/dev/md0 rw netif_num=1 syno_hw_version=DS216J syno_fw_version=M.115 console=ttyS0,115200n8 mem=512M`

## 4. 重新打包

```bash
./build.sh burn s805-onecloud
./build.sh burn s805-zqb2
```

产物在 `build/out/s805-onecloud/ds116/` 与 `build/out/s805-zqb2/ds216j/`。  
依赖：`curl`、`sha1sum`、`sha256sum`、`python3`；脚本会自动下载并校验 `AmlImg v0.3.1`（linux/amd64）与玩客云 U-Boot 底包。  
赚钱宝二代底包 `prebuilt/ws1508-uboot-dsm.burn.img` 已入库（1.36MB）：由 dann2333/ws1508-armbian 的 U-Boot 源码用 GCC 12.2 重建，仅把 `nandargs` 改为 DSM 启动参数，并应用 `-mfloat-abi=softfp -fgnu89-inline -fcommon`、`bin2code` Python 化、libgcc ABI 放行等本地编译修正。

## 5. 已知限制（真机验证前）

- 两台设备均未做真机串口验收；DSM 是否能把 USB 硬盘识别为系统盘取决于 DSM 的 armada38x 内核 USB 存储驱动与安装器逻辑（DS216j/DS116 硬件本身无 USB 启动设计，当前路线是把 USB 硬盘当系统盘）。
- NAND 版会改写 U-Boot 默认环境 `nandargs`；eMMC 版走 FAT `boot.scr`，不依赖该变量。
- 线刷会清空原厂系统；请先备份原机固件。玩客云底包来自 `hzyitc/u-boot`，赚钱宝二代来自 `dann2333/ws1508-armbian`。
