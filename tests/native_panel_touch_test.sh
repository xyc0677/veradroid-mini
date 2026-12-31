#!/bin/sh
# #773：极速面板从 Kindle 回来以后每次都变成完整面板。native_panel_touch 在没有 KFB_TOUCH（命令监听是新起的）时也要找到虚拟触摸屏，
# 不能退到被 veradroid-input 占着的真触摸屏。设备列表用真机的格式（"H: Handlers=event2"，没有空格）。
cd "$(dirname "$0")/.." || exit 2
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/dev" "$T/w" "$T/x"
ln -s /dev/null "$T/dev/event1"; ln -s /dev/null "$T/dev/event2"; ln -s /dev/null "$T/dev/event12"
sed "s#/dev/input/#$T/dev/#g" host/boot/lib/nativepanel.sh > "$T/np.sh"
sed "s#/dev/input/#$T/dev/#g" host/boot/lib/container.sh | sed -n '/^input_find() {/,/^}/p' > "$T/find.sh"
W=$T/w; X=$T/x; SYS=$T/sys; VD=$T/vd; KFB_TOUCH=
. "$T/np.sh"; . "$T/find.sh"
f=0
ck() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; f=1; fi; }
list() { # $1 = 虚拟触摸屏的 Handlers
    printf 'I: Bus=0018 Vendor=0000\nN: Name="cyttsp5_mt"\nP: Phys=\nH: Handlers=event1 \nB: EV=b\n\n'
    [ -n "$1" ] && printf 'I: Bus=0003 Vendor=0001\nN: Name="veradroid-touch"\nP: Phys=\nH: Handlers=%s \nB: EV=b\n\n' "$1"
    printf 'I: Bus=0003 Vendor=0001\nN: Name="veradroid-keys"\nH: Handlers=kbd event3 \nB: EV=3\n\n'
}
NP_INPUT_DEVICES=$T/list
list event2 > "$T/list";        rm -f "$W/minipanel.touch"; ck "没有 KFB_TOUCH 也找到虚拟触摸屏" "$(native_panel_touch)" "$T/dev/event2"
ck "找到以后记进缓存" "$(cat "$W/minipanel.touch" 2>/dev/null)" "$T/dev/event2"
list event12 > "$T/list";       rm -f "$W/minipanel.touch"; ck "两位数的设备号" "$(native_panel_touch)" "$T/dev/event12"
list "mouse0 event2" > "$T/list"; rm -f "$W/minipanel.touch"; ck "前面还有别的 handler" "$(native_panel_touch)" "$T/dev/event2"
KFB_TOUCH=$T/dev/event1
list "" > "$T/list";            rm -f "$W/minipanel.touch"; ck "没有虚拟触摸屏时用 KFB_TOUCH" "$(native_panel_touch)" "$T/dev/event1"
exit $f
