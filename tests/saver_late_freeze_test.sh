#!/bin/sh
# 进屏保时忙着没冻结的，忙完补冻结（sleep.sh saver_tick）：以前一直开到用户按亮
cd "$(dirname "$0")/.." || exit 1
fail=0; is() { if eval "$2"; then echo "ok: $1"; else echo "FAIL: $1"; fail=1; fi; }
L=host/boot/lib/sleep.sh; D=$(mktemp -d); W=$D/w
eval "$(sed -n '/^saver_tick()/,/^}/p;/^saver_tick_woke()/p' $L)"; eval "$(grep '^rd()' host/boot/lib/bgnice.sh)"; eval "$(grep '^fis()' host/boot/lib/bgnice.sh)"
t() { echo "$*" >> $D/log; }; pkg_busy() { [ -f $D/busy ]; }; sleep_state() { cat $D/state; }; android_freeze() { echo freeze >> $D/log; [ ! -f $D/nofz ]; }
sleep_wifi_off() { echo wifioff >> $D/log; }; sleep_apply() { echo "apply $1" >> $D/log; }; lock_wait() { :; }
SEC=30; date() { if [ "$1" = +%S ]; then echo $SEC; else command date "$@"; fi; }
n() { grep -c "$1" $D/log 2>/dev/null || true; }
reset() { rm -rf $W $D/log $D/busy $D/nofz; mkdir -p $W; : > $W/booted; : > $W/saver_nofreeze; echo saver > $D/state; echo saver > $W/sleep.cur; : > $D/log; }
reset; : > $D/busy; saver_tick; saver_tick; is "还在忙：不冻" '[ "$(n ^freeze)" = 0 ]'
rm -f $D/busy; saver_tick; is "第一轮不忙：先等" '[ "$(n ^freeze)" = 0 ]'
saver_tick; is "连着两轮不忙：冻结并关 Wi-Fi" '[ "$(n ^freeze)" = 1 ] && [ "$(n wifioff)" = 1 ] && [ -f $W/saver_frozen ] && [ ! -f $W/saver_nofreeze ] && [ ! -d $W/sleep.lock ]'
reset; saver_tick; SEC=05; saver_tick; is "每分钟头 12 秒不冻" '[ "$(n ^freeze)" = 0 ]'; SEC=30
reset; : > $W/fwd.id; saver_tick; saver_tick; saver_tick; is "传书开着：不冻" '[ "$(n ^freeze)" = 0 ]'
reset; : > $W/splash.on; saver_tick; saver_tick; is "还在开机：不冻" '[ "$(n ^freeze)" = 0 ]'
reset; saver_tick; echo active > $W/sleep.cur; saver_tick; is "按亮了：不冻、记号清掉" '[ "$(n ^freeze)" = 0 ] && [ ! -f $W/saver.idle ]'
reset; saver_tick; echo active > $D/state; saver_tick; is "powerd 已经醒了：不冻" '[ "$(n ^freeze)" = 0 ]'
reset; : > $D/nofz; saver_tick; saver_tick; is "冻不住：保持没冻的记号" '[ -f $W/saver_nofreeze ] && [ ! -f $W/saver_frozen ] && [ "$(n wifioff)" = 0 ]'
reset; saver_tick; mkdir $W/sleep.lock; saver_tick; is "正在进出屏保：这一轮不动" '[ "$(n ^freeze)" = 0 ]'
android_freeze() { echo freeze >> $D/log; echo active > $D/state; }
reset; saver_tick; saver_tick; is "冻结时正好按亮：补做醒来" '[ "$(n "apply active")" = 1 ]'
is "看门狗每轮调" "grep -q 'saver_tick >/dev/null 2>&1 && saver_tick' host/boot/lib/watchdog.sh"
rm -rf "$D"; exit $fail
