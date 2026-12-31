#!/bin/sh
# 强制重启后系统盘日志没收尾，排障脚本也要读得到运行日志（12-29 KT2）：ext3 机型先挂可写 loop、文件系统只读
set -eu
D=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
A=$D/installer/VeraDroid-Mini-Repair.sh
cmp -s "$A" "$D/host/boot/repair/VeraDroid-Mini-Repair.sh" || { echo "FAIL: 两份排障脚本不一致"; exit 1; }
sed -n '/^ro_ext3_mount() {/,/^}/p' "$A" | sed "s#/dev/loop\[0-9\]\* /dev/loop/\[0-9\]\*#$T/l0 $T/l1 $T/l2#; s#\[ -b #[ -e #" > "$T/f.sh"
grep -q "$T/l1" "$T/f.sh" || { echo "FAIL: 没取到函数"; exit 1; }
run() { # $1 = mount 返回值
    : > "$T/log"; touch "$T/l0" "$T/l1" "$T/l2"
    ( losetup() { echo "losetup $*" >> "$T/log"; case "$1" in -d) return 0 ;; esac
          [ $# = 2 ] && return 0; [ "$1" = "$T/l0" ]; }          # l0 已被占用
      mount() { echo "mount $*" >> "$T/log"; return "$MR"; }
      MR=$1; SYSTEM_IMG=$T/img; _TMP_RO_MNT=$T/m; _RO_LOOP=
      . "$T/f.sh"; r=0; ro_ext3_mount || r=$?; echo "r=$r loop=$_RO_LOOP" )
}
o=$(run 0); [ "$o" = "r=0 loop=$T/l1" ] || { echo "FAIL: 成功路径 $o"; exit 1; }
grep -qx "mount -t ext3 -o ro $T/l1 $T/m" "$T/log" || { echo "FAIL: 挂载参数"; cat "$T/log"; exit 1; }
! grep -q "losetup $T/l0 $T/img" "$T/log" || { echo "FAIL: 动了占用中的 loop"; exit 1; }
o=$(run 1); [ "$o" = "r=1 loop=" ] || { echo "FAIL: 失败路径 $o"; exit 1; }
grep -qx "losetup -d $T/l1" "$T/log" || { echo "FAIL: 挂不上时没释放 loop"; exit 1; }
grep -q 'losetup -d "$_RO_LOOP"' "$A" || { echo "FAIL: 用完没释放 loop"; exit 1; }
echo "PASS repair_dirty_ext3_test"
