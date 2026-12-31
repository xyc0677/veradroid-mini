#!/bin/sh
# 息屏时还有安装 / 下载 / 开机没做完：powerd 进 readyToSuspend 时请它推迟休眠；别的状态不设、做完不设、一次屏保有上限
cd "$(dirname "$0")/.." || exit 1
fail=0; is() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: [$2] != [$3]"; fail=1; fi; }
for F in host/boot/lib/sleep.sh; do
T=$(mktemp -d) || exit 1; W=$T/w; mkdir -p "$W"; NOW=1000
sed -n '/^saver_defer_want() {/,/^}/p;/^saver_defer() {/,/^}/p' "$F" > "$T/f.sh"; . "$T/f.sh"
stat() { date +%s; }; alive() { [ -f "$1" ]; }; sw_now() { sw_n=$NOW; }; t() { echo "$*" >> "$T/log"; }; RC=0
vd_timeout() { shift; echo "$*" >> "$T/set"; return $RC; }
n() { [ -f "$T/set" ] && grep -c 'deferSuspend 30' "$T/set" || echo 0; }
sdf_t0=; sdf_n=0; : > "$W/saver_nofreeze"
saver_defer readyToSuspend; is "$F 没事做：不推迟" "$(n)" 0
: > "$W/installing"
for s in screenSaver active suspended ''; do saver_defer "$s"; done; is "$F 别的状态不设" "$(n)" 0
RC=1; saver_defer readyToSuspend; is "$F powerd 不认：不记日志、不算次数" "$sdf_n/$([ -f "$T/log" ] && echo y)" "0/"
RC=0; rm -f "$T/set"; saver_defer readyToSuspend; NOW=1020; saver_defer readyToSuspend
is "$F 在装：每次都顺延，日志只记一行" "$(n)/$(wc -l < "$T/log" | tr -d ' ')" 2/1
NOW=1899; saver_defer readyToSuspend; NOW=1900; saver_defer readyToSuspend; is "$F 满 900 秒不再推" "$(n)" 3
NOW=1100; rm -f "$W/installing"; saver_defer readyToSuspend; is "$F 装完不推" "$(n)" 3
touch "$W/dl.active"; saver_defer readyToSuspend; is "$F 在下载：推" "$(n)" 4
rm -f "$W/dl.active"; : > "$W/splash.on"; saver_defer readyToSuspend; is "$F 开机没完：推" "$(n)" 5
: > "$W/saver_frozen"; saver_defer readyToSuspend; is "$F 已冻结：不推" "$(n)" 5
rm -f "$W/saver_frozen"; SAVER_DEFER_S=0; saver_defer readyToSuspend; is "$F SAVER_DEFER_S=0 关掉" "$(n)" 5; unset SAVER_DEFER_S
is "$F 轮询里接上了" "$(grep -c '^        saver_defer "\$sp_raw"' "$F")/$(grep -c 'saver_defer_want && sp_nap=5' "$F")/$(grep -c 'sdf_t0=; sdf_n=0$' "$F")" 1/1/1
unset -f stat alive sw_now t vd_timeout; rm -rf "$T"
done
exit $fail
