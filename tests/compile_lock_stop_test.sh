#!/bin/sh
# 锁屏预编译：微信读书正在启动时被结束，不到一秒又被系统拉起来（模拟器 12-31，真机 142 次里 2 台）。以前只结束一次，锁着屏干等 10 分钟。
#  A 结束一次就退：只结束一次  B 头两次结束后又被拉起来：第三次以后退掉，不再等  C 主循环里锁着屏还在跑：直接结束它，不走 am kill 等 10 分钟
cd "$(dirname "$0")/.." || exit 2
fail=0; T=$(mktemp -d) || exit 2; trap 'rm -rf "$T"' EXIT
for C in ${COMPILE_FILES:-host/pw6/boot/lib/compile.sh host/k49/boot/lib/compile.sh host/legacy/boot/lib/compile.sh host/boot/lib/compile.sh}; do
    [ -f "$C" ] || continue
    for n in 1 3; do
        echo 0 > $T/k; : > $T/log
        sed -n '/^compile_lock_begin()/,/^}/p' "$C" > $T/f.sh
        ( W=$T; . $T/f.sh
          compile_fg_raw() { echo app; }; compile_lock_write() { :; }; vd_timeout() { :; }; sleep() { :; }; t() { echo "$*" >> $T/log; }
          adb_sh() { case "$1" in *force-stop*) echo $(($(cat $T/k) + 1)) > $T/k ;; esac; }
          compile_app_running() { [ "$(cat $T/k)" -lt $n ]; }
          compile_lock_begin app )
        [ "$(cat $T/k)" = $n ] && ! grep -q "still has a process" $T/log || { echo "FAIL $C: needs $n stops, sent $(cat $T/k): $(cat $T/log)"; fail=1; }
    done
    grep -A3 'case "$crun " in \*" ${CLK:-/} "\*)' "$C" | grep -q 'am force-stop $CLK' || { echo "FAIL $C: main loop does not stop the locked app"; fail=1; }
done
[ $fail = 0 ] && echo "compile-lock-stop-test: PASS"; exit $fail
