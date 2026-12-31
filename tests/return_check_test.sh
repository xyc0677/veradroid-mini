#!/bin/sh
# 回 Kindle 后的自检：Kindle 的界面进程还停着（T 状态）就放开并记日志；Android 又起来了就不动
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
for F in host/boot/lib/framework.sh host/pw6/boot/lib/framework.sh host/k49/boot/lib/framework.sh host/legacy/boot/lib/framework.sh; do
    [ -f "$F" ] || continue
    T=$(mktemp -d); mkdir -p $T/fwd
    sleep 300 & P1=$!; sleep 300 & P2=$!
    kill -STOP $P1
    # /proc 在 macOS 上没有：把函数里读 /proc/<pid>/stat 改成读测试目录
    mkdir -p $T/proc/$P1 $T/proc/$P2
    echo "$P1 (awesome) T 1 1" > $T/proc/$P1/stat; echo "$P2 (KPPMainApp) S 1 1" > $T/proc/$P2/stat
    { echo "t() { echo \"\$*\" >> $T/log; }"; echo "pidof() { case \$1 in awesome) echo $P1 ;; KPPMainApp) echo $P2 ;; esac; }"; sed -n '/^fw_return_check() {/,/^}/p' "$F" | sed "s#/proc/\\\$_rc_p/stat#$T/proc/\$_rc_p/stat#"; } > $T/f.sh
    : > $T/log; FWD=$T/fwd sh -c ". $T/f.sh; fw_return_check"
    grep -q "return-check: awesome ($P1) was still stopped" $T/log && ok "$F: stopped window manager is continued and logged" || bad "$F: not continued: $(cat $T/log)"
    grep -q "KPPMainApp" $T/log && bad "$F: touched a running process" || ok "$F: running processes left alone"
    grep -q "1 Kindle UI process(es) had been left stopped" $T/log && ok "$F: summary line" || bad "$F: no summary"
    : > $T/log; : > $T/fwd/paused; FWD=$T/fwd sh -c ". $T/f.sh; fw_return_check"
    [ -s $T/log ] && bad "$F: acted while Android is running again" || ok "$F: does nothing when Android was started again"
    kill -CONT $P1 2>/dev/null; kill $P1 $P2 2>/dev/null
    grep -q 'fw_return_check; type fw_home_check >/dev/null 2>&1 && { fw_home_check & }; type fw_scanner_wait' "$F" && ok "$F: runs in the after-return job, before waiting for the scanner" || bad "$F: not wired"
    rm -rf $T
done
[ $fail = 0 ] && echo "return-check-test: PASS" || { echo "return-check-test: FAIL"; exit 1; }
