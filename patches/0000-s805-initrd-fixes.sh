#!/bin/sh
# s805-syno-pack: initrd runtime fixes for Amlogic S805 (OneCloud) on DSM armada38x/DS116.
# 用法: 0000-s805-initrd-fixes.sh <initrd_root_dir>
# 环境: SOC=s805 ARCH=arm ENABLE_BOOTANIM=0
set -eu

_exit()
{
	printf '[s805-initrd] error: %s\n' "$*" >&2
	exit 1
}

log()
{
	printf '[s805-initrd] %s\n' "$*"
}

need_file()
{
	[ -r "$1" ] || _exit "$1 is missing"
}

install_overlay()
{
	root="$1"
	overlay="$(dirname "$0")/overlay"

	if [ ! -d "$overlay" ]; then
		log "overlay not found, skipping"
		return 0
	fi

	log "installing overlay files"
	cp -a "$overlay"/. "$root"/
	[ -f "$root/etc/udev/rules.d/50-mmc.rules" ] && chmod 0644 "$root/etc/udev/rules.d/50-mmc.rules"
}

# 在 linuxrc.syno.impl 里挂一个钩子：DSM 把 rootfs 挂到 $Mnt 后（.noroot 分支之前），
# 把 initrd 里修补过的 synoinfo.conf / model.dtb 同步进 rootfs，并安装 S805 额外模块。
install_model_sync_hook()
{
	root="$1"
	linuxrc="$root/linuxrc.syno.impl"
	script="$root/usr/syno/sbin/s805_sync_model_dtb.sh"
	hook='/bin/sh /usr/syno/sbin/s805_sync_model_dtb.sh "$Mnt"'

	need_file "$linuxrc"
	mkdir -p "$(dirname "$script")"
	cat >"$script" <<'EOF'
#!/bin/sh
# s805-syno-pack: sync patched initrd config into DSM rootfs on boot
RootMnt="$1"

[ -n "$RootMnt" ] || exit 0
[ -d "$RootMnt" ] || exit 0

set_synoinfo_kv()
{
	file="$1"
	key="$2"
	value="$3"
	tmp="${file}.s805.$$"

	[ -f "$file" ] || return 0

	/bin/grep -v "^${key}=" "$file" > "$tmp" 2>/dev/null || true
	echo "${key}=\"${value}\"" >> "$tmp"
	/bin/cat "$tmp" > "$file"
	/bin/rm -f "$tmp"
}

copy_model_dtb()
{
	dir="$1"

	[ -d "$RootMnt/$dir" ] || return 0
	[ -f "/$dir/model.dtb" ] || return 0

	/bin/cp -f "/$dir/model.dtb" "$RootMnt/$dir/model.dtb"
}

sync_synoinfo_disk_count()
{
	max_disks="$(/bin/get_key_value /etc.defaults/synoinfo.conf maxdisks 2>/dev/null)"
	[ -n "$max_disks" ] || max_disks=1
	internal_cfg="$(/bin/get_key_value /etc.defaults/synoinfo.conf internalportcfg 2>/dev/null)"
	usb_cfg="$(/bin/get_key_value /etc.defaults/synoinfo.conf usbportcfg 2>/dev/null)"

	for dir in etc.defaults etc; do
		[ -d "$RootMnt/$dir" ] || continue
		set_synoinfo_kv "$RootMnt/$dir/synoinfo.conf" maxdisks "$max_disks"
		[ -n "$internal_cfg" ] && set_synoinfo_kv "$RootMnt/$dir/synoinfo.conf" internalportcfg "$internal_cfg"
		[ -n "$usb_cfg" ] && set_synoinfo_kv "$RootMnt/$dir/synoinfo.conf" usbportcfg "$usb_cfg"
		if /bin/grep -q '^max_sys_raid_disks=' "$RootMnt/$dir/synoinfo.conf" 2>/dev/null || \
		   /bin/grep -q '^supportraid="yes"' "$RootMnt/$dir/synoinfo.conf" 2>/dev/null; then
			set_synoinfo_kv "$RootMnt/$dir/synoinfo.conf" max_sys_raid_disks "$max_disks"
		fi
		# 玩客云没有群晖的 i2c LED 调光芯片，关掉亮度调节避免 scemd 刷错误日志
		if /bin/grep -q '^support_led_brightness_adjustment="yes"' "$RootMnt/$dir/synoinfo.conf" 2>/dev/null; then
			set_synoinfo_kv "$RootMnt/$dir/synoinfo.conf" support_led_brightness_adjustment "no"
		fi
	done
}

sync_s805_extra_modules()
{
	src_dir="/usr/lib/s805-modules"
	dst_dir="$RootMnt/usr/lib/modules"
	stamp_src="$src_dir/stamp"
	stamp_dst="$dst_dir/.s805-modules.stamp"
	[ -d "$src_dir" ] || return 0
	[ -d "$dst_dir" ] || return 0
	[ -f "$src_dir/modules.tar.gz" ] || return 0

	want="$(/bin/cat "$stamp_src" 2>/dev/null || true)"
	cur="$(/bin/cat "$stamp_dst" 2>/dev/null || true)"
	[ -n "$want" ] && [ "$want" = "$cur" ] && return 0

	stage="/tmp/s805_ext_mods.$$"
	/bin/rm -rf "$stage"
	/bin/mkdir -p "$stage"
	/bin/gunzip -c "$src_dir/modules.tar.gz" | /bin/tar -xf - -C "$stage" 2>/dev/null || true
	for f in "$stage"/*.ko; do
		[ -f "$f" ] || continue
		name="${f##*/}"
		/bin/cp -f "$f" "$dst_dir/$name" 2>/dev/null || true
		/bin/chmod 0644 "$dst_dir/$name" 2>/dev/null || true
	done
	/bin/rm -rf "$stage"
	[ -n "$want" ] && printf '%s\n' "$want" > "$stamp_dst" 2>/dev/null || true
}

copy_model_dtb etc.defaults
copy_model_dtb etc
sync_synoinfo_disk_count
sync_s805_extra_modules
EOF
	chmod 0755 "$script"

	if grep -Fq "$hook" "$linuxrc"; then
		log "model.dtb root sync hook already installed"
		return 0
	fi

	log "installing model.dtb root sync hook"
	awk -v hook="$hook" '
		!done && $0 == "if [ -f ${Mnt}/.noroot ]; then" {
			print hook
			print ""
			done = 1
		}
		{ print }
		END {
			if (!done)
				exit 1
		}
	' "$linuxrc" >"$linuxrc.s805"
	mv -f "$linuxrc.s805" "$linuxrc"
	chmod 0755 "$linuxrc"
}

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

main()
{
	root="${1:-.}"
	[ -d "$root" ] || _exit "$root is not a directory"

	install_overlay "$root"
	install_model_sync_hook "$root"
	fix_webman_reboot "$root"
}

main "$@"