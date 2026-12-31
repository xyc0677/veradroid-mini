#!/bin/sh
# 开机直进逃生口（#527）：连续快速重启、超时看守、正常开机不误触发
cd "$(dirname "$0")/.." || exit 1
E=host/boot/direct-boot/escape.sh; fail=0
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
sh -n $E || bad syntax
T=$(mktemp -d); mkdir -p $T/state $T/logs $T/w
run() { DB_STATE=$T/state DB_LOGS=$T/logs DB_W=$T/w DB_NOW=$1 sh -c ". $E; $2"; }
: > $T/state/direct-boot.on
run 1000 db_escape_check && bad "第 1 次开机不该逃生" || ok "第 1 次开机正常"
run 1100 db_escape_check && bad "第 2 次开机不该逃生" || ok "10 分钟内第 2 次开机正常"
[ -f $T/state/direct-boot.on ] || bad "第 2 次就把开关删了"
run 1200 db_escape_check && ok "10 分钟内第 3 次开机逃生" || bad "第 3 次没逃生"
[ -f $T/state/direct-boot.on ] && bad "逃生后开关还在" || ok "逃生后开关已关"
grep -q "boots within" $T/state/direct-boot-escape.log 2>/dev/null && ok "记了原因" || bad "没记原因"
# 间隔超过 10 分钟：计数归零
: > $T/state/direct-boot.on; rm -f $T/state/boot-last-ts $T/state/boot-quick-count
run 1000 db_escape_check; run 1100 db_escape_check; run 5000 db_escape_check && bad "隔了很久还逃生" || ok "隔 10 分钟以上计数归零"
run 5100 db_escape_check && bad "归零后第 2 次就逃生" || ok "归零后重新数"
# 时钟倒退、坏数据
echo abc > $T/state/boot-quick-count; run 100 db_escape_check && bad "时钟倒退被当成快速重启" || ok "时钟倒退不算"
# 看守：到点没起来 → 关开关；起来了 / 有 ok 标记 → 不动
: > $T/state/direct-boot.on; : > $T/w/direct-boot.active
DB_WATCH_SECS=0 run 1 "db_escape_kindle() { :; }; db_escape_watch"; [ -f $T/state/direct-boot.on ] && bad "超时没关开关" || ok "超时没起来 → 关开关"
: > $T/state/direct-boot.on; : > $T/w/direct-boot.active; : > $T/w/booted
DB_WATCH_SECS=0 run 1 "db_escape_watch"; [ -f $T/state/direct-boot.on ] && ok "Android 已起来不动" || bad "已起来还被关"
rm -f $T/w/booted; : > $T/w/direct-boot.ok
DB_WATCH_SECS=0 run 1 "db_escape_watch"; [ -f $T/state/direct-boot.on ] && ok "有成功标记不动" || bad "有成功标记还被关"
# 接线
grep -q 'direct-boot/escape.sh' host/boot/veradroid.sh && grep -q 'db_escape_check' host/boot/veradroid.sh && ok "veradroid.sh 已接" || bad "veradroid.sh 没接"
grep -q 'direct-boot.ok' host/boot/lib/afterboot.sh && ok "afterboot 写成功标记" || bad "afterboot 没写成功标记"
rm -rf $T
[ $fail = 0 ] && echo "direct_boot_escape_test: PASS" || { echo "direct_boot_escape_test: FAIL"; exit 1; }
