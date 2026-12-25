# 玩客云（S805）安装说明 —— 草案，[待真机验证]

> 本文是目标流程，**尚未在真机上验证**。所有涉及短接/线刷的步骤请先确认你的板子版本。

## 1. 准备

- 一个 U 盘或 TF 卡（≥128MB，FAT32）
- USB-A 公对公线 + USB Burning Tool（Amlogic 线刷工具，Windows）
- 串口：板子 UART 排针（3.3V TTL，115200 8N1），接法 `ttyAML0`

## 2. 刷 u-boot（机器已经有社区 u-boot 可跳过）

玩客云出厂 u-boot 可以用社区 hinas 底包替换（`hinas-onecloud` / 海纳思）。底包自带
`boot.scr` 自动脚本机制：上电后 u-boot 从 **mmc 0:1（FAT32）** 读 `boot.scr` 执行。

## 3. 写引导分区

把 `build/out/s805-onecloud/ds116/boot.img` 写到 eMMC 的第一个分区（或整盘 dd 到 U 盘）：

```bash
# U 盘方式（推荐先这样验证，不动 eMMC）
sudo dd if=build/out/s805-onecloud/ds116/boot.img of=/dev/sdX bs=1M conv=fsync
```

`boot.img` 内含（FAT32，卷标 BOOTDISK）：

| 文件 | 说明 |
|---|---|
| `boot.scr` | u-boot autoscript：设 bootargs，load 三个 uImage，`bootm` |
| `zImage` | 自编 meson8b DSM 内核（u-boot legacy uImage，load 0x01008000） |
| `rd.bin` | 修补过的 DS116 initrd（uImage） |
| `meson8b_onecloud.dtb` | 玩客云设备树（FAT 内 8.3 短名 MESON8B.DTB） |

## 4. 首次启动（安装 DSM）

1. 串口看日志，确认：
   - `Linux version 3.10.108 ...`
   - initrd 挂载并执行 `/linuxrc.syno`
2. 同网段用 Synology Assistant / `find.synology.com` 搜索设备（型号 DS116）。
3. 上传官方 `DSM_DS116_90080.pat` 完成安装 —— 安装目标盘选 **eMMC（mmcblk0）** 或 USB 盘。
4. 安装后重启，`root=/dev/md0` 从系统软 RAID 挂 rootfs。

## 5. 已知待验证项 / 可能卡住的地方

- meson8b 内核已完成编译并打入 `boot.img`，但**尚未在真机验证**；串口应看到 `Linux version 3.10.108` 与 `ttyS0` 日志。
- meson8b 内核能否与 DS116 initrd 里的 `synobios.ko` 对上（vermagic `3.10.108` 相同，但平台符号不同）。
- DSM 的盘位发现：`synoinfo.conf` 里只有 1 个内置槽位（DS116 设计），eMMC 作为系统盘是否被 Storage Manager 认作内部盘。
- USB 盘能否创建存储池（DSM 默认把 USB 当外接设备）。
- 网卡 MAC 固定（`mac1=` bootarg）与 eth0 命名（meson8b stmmac → eth0）。
- Web UI 重启路径（已 patch `/sbin/reboot -f`）。