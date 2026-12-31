#!/bin/sh
# 冻结时看门狗名下还在等的 dumpsys 要结束掉（freeze.sh freeze_unblock）；别人的、没冻结时的不动
cd "$(dirname "$0")/.." || exit 1
fail=0; is() { if eval "$2"; then echo "ok: $1"; else echo "FAIL: $1"; fail=1; fi; }
for f in host/pw6/boot/lib/freeze.sh host/k49/boot/lib/freeze.sh host/legacy/boot/lib/freeze.sh host/boot/lib/freeze.sh; do
    [ -f $f ] || continue
    D=$(mktemp -d); W=$D; FU_PROC=$D/proc
    eval "$(sed -n '/^freeze_unblock()/,/^}/p' $f)"
    t() { echo "$*" >> $D/log; }; freezer_state() { echo $ST; }; pidof() { echo 400 500; }; kill() { echo "$*" >> $D/killed; }
    pp() { mkdir -p $D/proc/$1; printf 'Name:\tx\nPPid:\t%s\n' $2 > $D/proc/$1/status; }
    echo 100 > $W/watchdog.pid
    pp 400 300; pp 300 200; pp 200 100; pp 100 1       # 看门狗 -> 子 shell -> sh -> dumpsys
    pp 500 310; pp 310 210; pp 210 1                   # 别人起的
    ST=THAWED; freeze_unblock; is "$f 没冻结：不动" '[ ! -f $D/killed ]'
    ST=FROZEN; freeze_unblock; is "$f 冻结：只结束看门狗名下的" '[ "$(tr "\n" "|" < $D/killed)" = "-9 400|-CONT 300 200|" ] && grep -q "pid 400" $D/log'
    rm -f $D/killed $W/watchdog.pid; freeze_unblock; is "$f 没有看门狗：不动" '[ ! -f $D/killed ]'
    is "$f 冻结时排上" "sed -n '/^android_freeze()/,/^}/p' $f | grep -q 'freeze_unblock ) </dev/null'"
    unset -f kill pidof; rm -rf "$D"
done
exit $fail
