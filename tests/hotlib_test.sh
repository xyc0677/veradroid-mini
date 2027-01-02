#!/bin/sh
# 系统库不压缩副本（squashfs.sh sqsh_hotlib_*）：拷贝、校验、空间不够、绑定、空间紧张时删掉
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT
F() { echo "FAIL: $*"; exit 1; }
SYS=$T/sys; R=$SYS/rootfs; W=$T/w; VD=$T/vd; mkdir -p "$SYS" "$R/system/lib/hw" "$W" "$VD" "$T/img/lib/hw" "$T/bin"
echo a > "$T/img/lib/liba.so"; echo h > "$T/img/lib/hw/h.so"; echo img > "$SYS/system.sqsh"; : > "$W/sqsh.mounted"
dev=$(ls /dev/loop[0-9]* /dev/sd* /dev/nvme*n* /dev/vd* /dev/mmcblk* /dev/dm-* 2>/dev/null | while read -r x; do [ -b "$x" ] && { echo "$x"; break; }; done)
[ -n "$dev" ] || { echo "SKIP: no block device"; exit 0; }
echo "$dev" > "$W/sqsh.loop"
t() { echo "$*" >> "$T/log"; }
FREE=900000
df() { echo "x"; echo "d 1 1 $FREE 1% /"; }
mount() { echo "mount $*" >> "$T/log"; case "$*" in *squashfs*) for m; do :; done; cp -a "$T/img/." "$m/";; esac; }
umount() { echo "umount $*" >> "$T/log"; case "$1" in "$W/sqsh.src") rm -rf "$W/sqsh.src/lib";; esac; }
. host/boot/lib/squashfs.sh
D=$(sqsh_hot_dir "$SYS/system.sqsh")-lib
FREE=100000; sqsh_hotlib_prepare; [ ! -e "$D" ] || F "copied without room"
SQSH_HOTLIB=0; FREE=900000; sqsh_hotlib_prepare; [ ! -e "$D" ] || F "copied while off"; SQSH_HOTLIB=1
sqsh_hotlib_prepare; [ -f "$D/.complete" ] && cmp -s "$T/img/lib/hw/h.so" "$D/hw/h.so" || F "copy missing"
[ ! -d "$W/sqsh.src" ] || F "source mount left behind"
: > "$T/log"; sqsh_hotlib_bind "$SYS/system.sqsh" 0; grep -q "mount --bind $D $R/system/lib" "$T/log" || F "not bound"
mkdir -p "$SYS/hotboot/1-1" "$SYS/hotboot/1-1-lib"; sqsh_hot_prepare; [ -f "$D/.complete" ] || F "arm copy step removed the library copy"
[ ! -d "$SYS/hotboot/1-1-lib" ] || F "old image's library copy kept"
: > "$T/log"; FREE=50000; sqsh_hotlib_bind "$SYS/system.sqsh" 0; [ ! -e "$D" ] || F "not removed when space is low"
grep -q 'mount --bind' "$T/log" && F "bound although removed"
# 卸载顺序：lib 要在 lib/hw、libvdshim.so 后面
awk '/^sqsh_umount\(\) \{/{p=1} p&&/system\/lib\/hw" /{h=NR} p&&/system\/lib" /{l=NR} p&&/^}/{exit} END{exit !(h&&l>h)}' host/boot/lib/squashfs.sh || F "umount order"
echo PASS
