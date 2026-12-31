#!/bin/sh
# timing.log：计时区间里 Android 被冻结过的记录在行尾标 ~frozen（统计时剔除）；exit 本身包含冻结，不标
cd "$(dirname "$0")/.." || exit 1
C=host/boot/lib/common.sh; [ -f "$C" ] || C=host/pw6/boot/lib/common.sh
Z=${C%common.sh}freeze.sh
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
T=$(mktemp -d)
{ echo "W=$T"; sed -n '/^tm_put() {/,/^}/p;/^tm_log() {/,/^}/p' "$C"; echo 'tm_now() { TM_NOW=100000; }'; } > $T/f.sh
run() { sh -c ". $T/f.sh; $1"; }
run 'tm_log boot 40000 "cold start"'; grep -q 'boot 60000ms cold start$' $T/timing.log && ok "no freeze marker file: plain record" || bad "plain record: $(cat $T/timing.log)"
echo 30000 > $T/tm.frz; : > $T/timing.log
run 'tm_log boot 40000 "cold start"'; grep -q 'boot 60000ms cold start$' $T/timing.log && ok "freeze before the start: not marked" || bad "old freeze marked: $(cat $T/timing.log)"
echo 70000 > $T/tm.frz; : > $T/timing.log
run 'tm_log boot 40000 "cold start"'; grep -q 'boot 60000ms cold start ~frozen$' $T/timing.log && ok "freeze inside the interval: marked ~frozen" || bad "not marked: $(cat $T/timing.log)"
: > $T/timing.log
run 'tm_log exit 40000 "freeze app=x"'; grep -q 'exit 60000ms freeze app=x$' $T/timing.log && ok "exit is never marked" || bad "exit marked: $(cat $T/timing.log)"
echo garbage > $T/tm.frz; : > $T/timing.log
run 'tm_log wake 40000 "w"'; grep -q 'wake 60000ms w$' $T/timing.log && ok "bad marker content ignored" || bad "bad marker: $(cat $T/timing.log)"
rm -rf $T
grep -q 'echo "\$TM_NOW" > \$W/tm.frz' "$Z" && ok "android_freeze records the moment" || bad "android_freeze does not write tm.frz"
[ $fail = 0 ] && echo "timing_frozen_test: PASS" || { echo "timing_frozen_test: FAIL"; exit 1; }
