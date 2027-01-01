#!/bin/sh
# 关着 Wi-Fi 时不去下微信读书加速包、也不占重试次数；连上网后再下
cd "$(dirname "$0")/.." || exit 1
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT; fail=0; ok() { echo "ok: $1"; }; bad() { echo "FAIL: $1"; fail=1; }
sed -n '/^weread_aot_autosync_tick() {/,/^}/p' host/boot/lib/mini-update.sh > $D/fn.sh
W=$D/w; SYS=$D/s; LOG=$D/log; mkdir -p $W $SYS/data/system; echo 'com.tencent.weread.eink 10001' > $SYS/data/system/packages.list; echo 1 > $W/booted
UP=0; net_host_up() { [ "$UP" = 1 ]; }; weread_aot_autosync() { echo run >> $D/ran; }; renice() { :; }; ionice() { :; }
. $D/fn.sh
for i in 1 2 3 4 5 6; do weread_aot_autosync_tick; done; wait
[ ! -f $D/ran ] && [ ! -f $W/weread.aot.sync.started ] && [ ! -f $W/weread.aot.sync.retry ] && ok "没网：不下、不占次数" || bad "没网也开始了"
UP=1; : > $W/wifi.useroff; weread_aot_autosync_tick; weread_aot_autosync_tick; weread_aot_autosync_tick; wait; [ ! -f $D/ran ] && ok "用户关着 Wi-Fi：不下" || bad "用户关着还下"; rm -f $W/wifi.useroff
UP=1; weread_aot_autosync_tick; wait; [ ! -f $D/ran ] && ok "刚连上那一轮先让一让" || bad "刚连上就下"
UP=0; weread_aot_autosync_tick; UP=1; weread_aot_autosync_tick; wait; [ ! -f $D/ran ] && ok "中间又断过：重新数" || bad "断过还接着数"
weread_aot_autosync_tick; wait; [ -f $D/ran ] && ok "连上以后会下" || bad "连上以后没下"
weread_aot_autosync_tick; weread_aot_autosync_tick; wait; [ "$(wc -l < $D/ran)" -eq 1 ] && ok "只下一次" || bad "重复下"
exit $fail
