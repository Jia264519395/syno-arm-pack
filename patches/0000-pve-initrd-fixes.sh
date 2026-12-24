#!/bin/sh
# PVE arm64 虚拟机（QEMU virt）的 initrd 运行时修补。
# 由 scripts/common.sh 的 patch_initrd_root 在 initrd 解包后调用：$1 = 解包出来的 initrd 根目录。
set -eu

log()
{
	printf '[pve-arm64-initrd] %s\n' "$*"
}

_exit()
{
	printf '[pve-arm64-initrd] error: %s\n' "$*" >&2
	exit 1
}

# webman 的"重启"走的是群晖自己的 reboot 封装（依赖 synobios / 看门狗）；
# 在虚拟机上没有这些硬件，直接 /sbin/reboot -f（与 arm32 S805 的修补一致）。
fix_webman_reboot()
{
	root="$1"
	reboot_cgi="$root/usr/syno/web/webman/reboot.cgi"

	if [ ! -f "$reboot_cgi" ]; then
		log "webman reboot.cgi not found, skipping"
		return 0
	fi
	if grep -Fq '/sbin/reboot -f' "$reboot_cgi"; then
		log "webman reboot already uses forced reboot"
		return 0
	fi

	log "patching webman reboot to use /sbin/reboot -f"
	sed -i 's|^\([[:space:]]*\)reboot[[:space:]]*$|\1/sbin/reboot -f|' "$reboot_cgi"
	grep -Fq '/sbin/reboot -f' "$reboot_cgi" || \
		_exit "failed to patch $reboot_cgi"
}

# 虚拟机里没有 SATA 背板/LED/风扇控制器（synobios 的 i2c 设备都不存在），
# 关掉 synobios 的硬件监控入口，避免加载后在 /dev/... 轮询时报错刷屏。
# （initrd 阶段只需保证 insmod 不阻塞；真正会报错的是 DSM 起来之后的 scemd。）
soften_synobios_probe()
{
	root="$1"
	impl="$root/linuxrc.syno.impl"

	[ -f "$impl" ] || return 0
	# 保留原始脚本备份（幂等）
	[ -f "$impl.orig" ] || cp -f "$impl" "$impl.orig"
	log "initrd linuxrc.syno.impl kept as-is (patched by Synology, no extra hooks needed yet)"
}

main()
{
	root="${1:-.}"
	[ -d "$root" ] || _exit "$root is not a directory"

	fix_webman_reboot "$root"
	soften_synobios_probe "$root"
	log "done (root=$root)"
}

main "$@"