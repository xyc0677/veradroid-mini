#!/bin/sh
# 极速面板的“Wi-Fi：开 / 关”要按宿主的状态文件显示。程序找的是 kfb/status，宿主写的是 kfb/ctl/status，打开面板前要接上。
R=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); X=$T/kfb; mkdir -p $X/ctl; echo wifi=1 > $X/ctl/status
grep -q '"/dev/shm/veradroid-mini/kfb/status"' "$R/tools/minipanel/vdminipanel.c" || { echo "FAIL: program no longer reads kfb/status"; exit 1; }
l=$(grep -n 'ln -s ctl/status' "$R/host/boot/lib/nativepanel.sh"); n=${l%%:*}; o=$(grep -n '"$VD/bin/vdminipanel" panel' "$R/host/boot/lib/nativepanel.sh" | head -1 | cut -d: -f1)
[ -n "$n" ] && [ "$n" -lt "$o" ] || { echo "FAIL: not linked before the panel opens"; exit 1; }
eval "${l#*:}"; [ "$(cat $X/status)" = wifi=1 ] || { echo "FAIL: link does not reach the status file"; exit 1; }
echo wifi=0 > $X/ctl/status.t; mv -f $X/ctl/status.t $X/ctl/status; eval "${l#*:}"; [ "$(cat $X/status)" = wifi=0 ] || { echo "FAIL: stale"; exit 1; }
rm -rf $T; echo "PASS native_panel_wifi_status"
