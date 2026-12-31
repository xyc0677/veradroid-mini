#!/bin/sh
# 回 Kindle 主页前等书库程序把 go 和 load 两个属性都注册好（走查 12-23：只等 go 时主页弹 “Application Error”）
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
F=host/boot/lib/framework.sh
T=$(mktemp -d); mkdir -p $T/sys
{
  echo 't() { echo "$*" >> '$T'/log; }'
  echo '_fw_now_s() { cat '$T'/now; }'
  echo 'sleep() { echo $(( $(cat '$T'/now) + 1 )) > '$T'/now; }'
  # lipc-probe 桩：$T/load_at 之后才有 load
  echo '_fw_tmo() { shift; case "$*" in *lipc-probe*) echo "w Str go"; [ "$(cat '$T'/now)" -ge "$(cat '$T'/load_at)" ] && echo "w Str load" ;; esac; return 0; }'
  sed -n '/^fw_kpp_load_wait() {/,/^}/p' $F
} > $T/f.sh
run() { SYS=$T/sys sh -c ". $T/f.sh; fw_kpp_load_wait $1; echo rc=\$?"; }
echo 100 > $T/now; echo 102 > $T/load_at; : > $T/log
[ "$(run 6)" = "rc=0" ] && [ "$(cat $T/now)" = 102 ] && grep -q "also answers load after 2s" $T/log && ok "load registered 2s after go: waits exactly that long" || bad "wait for load"
echo 100 > $T/now; echo 100 > $T/load_at; [ "$(run 6)" = "rc=0" ] && [ "$(cat $T/now)" = 100 ] && ok "load already there: no wait" || bad "waited although load was there"
echo 100 > $T/now; echo 999 > $T/load_at; : > $T/log
[ "$(run 6)" = "rc=1" ] && [ "$(cat $T/now)" = 106 ] && [ "$(cat $T/sys/kpp-noload)" = 1 ] && ok "no load property: gives up after the limit and counts it" || bad "limit"
echo 200 > $T/now; [ "$(run 6)" = "rc=1" ] && [ "$(cat $T/sys/kpp-noload)" = 2 ] || bad "second miss not counted"
echo 300 > $T/now; [ "$(run 6)" = "rc=1" ] && [ "$(cat $T/now)" = 300 ] && ok "after two misses it no longer waits" || bad "still waits on firmware without load"
echo 2 > $T/sys/kpp-noload; rm -f $T/sys/kpp-noload; echo 1 > $T/sys/kpp-noload; echo 100 > $T/now; echo 101 > $T/load_at
[ "$(run 6)" = "rc=0" ] && [ ! -f $T/sys/kpp-noload ] && ok "a later success clears the count" || bad "count not cleared"
rm -rf $T
sed -n '/^kindle_home() {/,/^}/p' $F > /tmp/kh.$$   # 只看 kindle_home 自己的函数体（别的函数里也有同样的命令）
n1=$(grep -n 'lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw go || \[ \$(( \$(_fw_now_s) - kh_t0 ))' /tmp/kh.$$ | head -1 | cut -d: -f1)
n2=$(grep -n 'fw_kpp_load_wait ${KH_LOAD_MAX:-6} || true' /tmp/kh.$$ | head -1 | cut -d: -f1)
n3=$(grep -n 'lipc-set-prop com.lab126.appmgrd start "app://com.lab126.KPPMainApp?view=KPP_HOME"' /tmp/kh.$$ | head -1 | cut -d: -f1)
rm -f /tmp/kh.$$
[ -n "$n1" ] && [ -n "$n2" ] && [ -n "$n3" ] && [ "$n1" -lt "$n2" ] && [ "$n2" -lt "$n3" ] && ok "kindle_home waits for load between seeing go and sending start" || bad "call order"
sh -n $F || bad "syntax"
[ $fail = 0 ] && echo "kpp-load-wait-test: PASS" || { echo "kpp-load-wait-test: FAIL"; exit 1; }
