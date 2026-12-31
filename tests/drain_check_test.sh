#!/bin/sh
# 冻着（屏保 / 回 Kindle）期间掉电的记录和提示：冻结时记一笔，解冻后对比；偏快才提示，一天最多一次
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
for E in host/boot/lib/energy.sh host/pw6/boot/lib/energy.sh host/k49/boot/lib/energy.sh host/legacy/boot/lib/energy.sh; do
    [ -f "$E" ] || continue
    FULL=1; case "$E" in host/boot/*) FULL=0 ;; esac
    T=$(mktemp -d); mkdir -p $T/w $T/x/ctl $T/sys
    { echo "t() { echo \"\$*\" >> $T/log; }"; sed -n '/^suspend_counts() {/,/^}/p;/^drain_mark() {/,/^}/p;/^drain_check() {/,/^}/p' "$E"; } > $T/f.sh
    # $1 冻结时电量 $2 冻结时充电 $3 时长秒 $4 解冻时电量 $5 解冻时充电
    run() { rm -f $T/w/drain.mark; : > $T/log; rm -f $T/x/ctl/notice.*
        W=$T/w X=$T/x SYS=$T/sys sh -c "date() { echo \$NOW; }; bat_level() { echo \$LV; }; bat_charging() { [ \$CH = 1 ]; }; . $T/f.sh
            NOW=1000000 LV=$1 CH=$2; drain_mark; NOW=\$((1000000 + $3)) LV=$4 CH=$5; drain_check"
        echo "notices=$(ls $T/x/ctl 2>/dev/null | grep -c '^notice\.') fast=$(grep -c 'faster than expected' $T/log) logged=$(grep -c 'energy: frozen for' $T/log)"; }
    exp_fast="notices=$FULL fast=1 logged=1"
    [ "$(run 90 0 7200 80 0)" = "$exp_fast" ] && ok "$E: 2 h, -10 %: flagged$([ $FULL = 1 ] && echo ', one notice')" || bad "$E: fast drain: $(run 90 0 7200 80 0)"
    if [ $FULL = 1 ]; then
        grep -q "." $T/x/ctl/notice.* 2>/dev/null && [ "$(wc -l < $(ls $T/x/ctl/notice.* | head -1) | tr -d ' ')" = 2 ] && ok "$E: notice file has a title line and a body line" || bad "$E: notice format"
        r=$(rm -f $T/w/drain.mark; W=$T/w X=$T/x SYS=$T/sys sh -c "date() { echo \$NOW; }; bat_level() { echo \$LV; }; bat_charging() { false; }; t() { :; }; . $T/f.sh; NOW=1010000 LV=80; drain_mark; NOW=1017200 LV=70; drain_check"; ls $T/x/ctl | grep -c '^notice\.')
        [ "$r" = 1 ] && ok "$E: second fast drain the same day: no second notice" || bad "$E: repeated notice: $r"
        rm -f $T/sys/drain.hinted
    fi
    [ "$(run 90 0 7200 89 0)" = "notices=0 fast=0 logged=1" ] && ok "$E: 2 h, -1 %: logged, not flagged" || bad "$E: slow drain: $(run 90 0 7200 89 0)"
    [ "$(run 90 0 1200 80 0)" = "notices=0 fast=0 logged=0" ] && ok "$E: 20 min: ignored" || bad "$E: short: $(run 90 0 1200 80 0)"
    [ "$(run 90 0 2700 80 0)" = "notices=0 fast=0 logged=1" ] && ok "$E: 45 min, -10 %: logged, too short to flag" || bad "$E: 45 min: $(run 90 0 2700 80 0)"
    [ "$(run 90 1 7200 80 0)" = "notices=0 fast=0 logged=1" ] && ok "$E: was charging when frozen: not flagged" || bad "$E: charging at start: $(run 90 1 7200 80 0)"
    [ "$(run 90 0 7200 95 1)" = "notices=0 fast=0 logged=1" ] && ok "$E: charging at thaw / level went up: not flagged" || bad "$E: charging at end: $(run 90 0 7200 95 1)"
    F=${E%energy.sh}freeze.sh
    grep -q 'type drain_mark >/dev/null 2>&1 && drain_mark' "$F" && grep -q '( sleep 12; drain_check )' "$F" && ok "$F: hooked into freeze and thaw" || bad "$F: not hooked"
    rm -rf $T
done
[ $fail = 0 ] && echo "drain-check-test: PASS" || { echo "drain-check-test: FAIL"; exit 1; }
