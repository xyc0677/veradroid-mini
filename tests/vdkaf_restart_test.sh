#!/bin/sh
# #568：更新 5 次以后顶替 com.lab126.kaf 的 vdkaf 再也没人起，powerd 忽略电源键。
# 现在：每次启动 Android 重置看门狗的重启计数；“界面已经暂停着”这条路（更新后直接启动）上 vdkaf 不在就直接起
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
for F in host/boot/lib/framework.sh host/pw6/boot/lib/framework.sh host/k49/boot/lib/framework.sh host/legacy/boot/lib/framework.sh; do
    [ -f "$F" ] || continue
    T=$(mktemp -d); mkdir -p $T/w $T/fwd
    # 取 framework_stop 里从“重置计数”到这一段的 fi
    awk '/^    rm -f \$W\/vdkaf.restarts$/ { on = 1 } on { print } on && /^    fi$/ { exit }' "$F" > $T/blk.sh
    [ -s $T/blk.sh ] || { bad "$F: block not found"; rm -rf $T; continue; }
    grep -E '^(fis|rd)\(\) \{' "$F" > $T/h.sh   # 读小文件的两个辅助函数（库文件开头）
    run() { # $1 模式 $2 vdkaf 是否活着(0/1) $3 是否已暂停(0/1)
        echo 5 > $T/w/vdkaf.restarts; echo "$1" > $T/fwd/mode; : > $T/log
        W=$T/w FWD=$T/fwd sh -c ". $T/h.sh; t() { echo \"\$*\" >> $T/log; }; framework_paused() { [ $3 = 1 ]; }; alive() { [ $2 = 1 ]; }; vdkaf_start() { echo STARTED >> $T/log; }
            f() { eval \"\$(cat $T/blk.sh)\"; echo NOT_RETURNED >> $T/log; }; f"
        echo "counter=$([ -f $T/w/vdkaf.restarts ] && echo kept || echo reset) started=$(grep -c STARTED $T/log) returned=$(grep -c NOT_RETURNED $T/log | sed 's/0/y/;s/1/n/')"; }
    [ "$(run stop 0 1)" = "counter=reset started=1 returned=y" ] && ok "$F: already paused, stop mode, vdkaf gone: started right away, counter reset" || bad "$F: $(run stop 0 1)"
    [ "$(run stop 1 1)" = "counter=reset started=0 returned=y" ] && ok "$F: vdkaf alive: not started twice" || bad "$F: alive: $(run stop 1 1)"
    [ "$(run freeze 0 1)" = "counter=reset started=0 returned=y" ] && ok "$F: framework kept (freeze): no vdkaf" || bad "$F: freeze: $(run freeze 0 1)"
    [ "$(run stop 0 0)" = "counter=reset started=0 returned=n" ] && ok "$F: normal start: counter reset, goes on to the usual path" || bad "$F: normal: $(run stop 0 0)"
    rm -rf $T
done
[ $fail = 0 ] && echo "vdkaf-restart-test: PASS" || { echo "vdkaf-restart-test: FAIL"; exit 1; }
