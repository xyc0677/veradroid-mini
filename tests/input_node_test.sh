#!/bin/sh
# 触摸节点在容器自己的 /dev 里新建（udev 改宿主节点的权限影响不到）；开机后发现 Android 没打开触摸屏就重新交一次
cd "$(dirname "$0")/.." || exit 1
fail=0; is() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: [$2] != [$3]"; fail=1; fi; }
B=host/boot/lib; T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT
is "节点都走 ci_node，不再直接绑触摸和按键" "$(grep -cE 'mount --bind "\$(TOUCH|KEYS|KFB_BTKEYS|KFB_STYLUS)"' $B/container.sh)" 0
mkdir -p "$T/r/dev/input" "$T/sys/class/input/event7" "$T/bin"; echo 13:71 > "$T/sys/class/input/event7/dev"
sed -n '/^ci_node()/,/^}/p' $B/container.sh | sed "s#/sys/class#$T/sys/class#; s#\[ -c \"#[ -e \"#" > "$T/f.sh"; . "$T/f.sh"
R=$T/r; mknod() { echo "mknod $*" | sed "s#$T##" >> "$T/log"; [ "${NOK:-0}" = 1 ] && return 1; [ "$1" = -m ] && shift 2; : > "$1"; }; mount() { echo "mount $*" | sed "s#$T##g" >> "$T/log"; }
ci_node event0 /dev/input/event7; is "新建节点，权限 666" "$(cat "$T/log")" "mknod -m 666 /r/dev/input/event0 c 13 71"
: > "$T/log"; NOK=1; ci_node event0 /dev/input/event7; is "建不了退回绑定" "$(tail -n 1 "$T/log")" "mount --bind /dev/input/event7 /r/dev/input/event0"; NOK=0
# 开机后检查
W=$T/w; P=$T/proc; mkdir -p "$W" "$P/50/root/dev/input" "$P/60/fd"; echo 50 > "$W/pid"; echo 1 > "$W/input.pid"; : > "$P/50/root/dev/input/event0"
sed -n '/^input_open_check()/,/^}/p' $B/input.sh | sed "s#/proc/#$P/#g; s#/sys/class#$T/sys/class#" > "$T/g.sh"; . "$T/g.sh"
pidof() { echo 60; }; input_sysname() { echo event7; }; t() { echo "$*" >> "$T/tl"; }
ln -s /dev/input/event1 "$P/60/fd/9"; ln -s /dev/input/event0 "$P/60/fd/8"; : > "$T/log"; : > "$T/tl"
input_open_check; is "已经打开：不动，日志记一行" "$(cat "$T/log" "$T/tl")" "input: android has the touch screen open (event0)"
rm -f "$P/60/fd/8"; input_open_check; is "没打开：换名字重新交" "$(cat "$T/log") $(cat "$W/input.nodes")" "mknod -m 666 /proc/50/root/dev/input/event20 c 13 71 event20"
is "日志写明" "$(grep -c 'handed it over again as event20' "$T/tl")" 1
: > "$T/log"; ln -s /dev/input/event20 "$P/60/fd/7"; input_open_check; is "重新交过并打开了：不再交" "$(cat "$T/log")" ""
rm -f "$P/60/fd/7"; : > "$W/saver_frozen"; input_open_check; is "冻结时不查" "$(cat "$T/log")" ""
is "开机完成后调用" "$(grep -c '&& input_open_check' $B/afterboot.sh)" 1
exit $fail
