#!/bin/sh
# 锁屏编译时应用自己又起来：停掉之前记下是谁叫起来的（compile_restart_why），每次锁屏最多两次，进诊断包
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok: $1"; }; bad() { echo "FAIL: $1"; fail=1; }
for v in mini; do
    C=host/boot/lib/compile.sh; D=$(mktemp -d); W=$D
    eval "$(sed -n '/^compile_restart_why()/,/^}/p' $C)"
    N=0; adb_sh_t() { echo "call $*" >> $D/calls; echo "ProcessRecord x"; }
    CAR_NAME=weread:seg; CRW_N=0
    compile_restart_why com.a; compile_restart_why com.a; compile_restart_why com.a; compile_restart_why com.a
    [ "$(wc -l < $D/calls | tr -d ' ')" = 2 ] && ok "$v 一次锁屏最多查两次" || bad "$v 查了 $(wc -l < $D/calls) 次"
    [ "$(grep -c 'com.a process=weread:seg' $W/compile-restart.txt)" = 2 ] && ok "$v 两次都记下了" || bad "$v 记录不对"
    CRW_N=0; compile_restart_why com.b
    grep -q com.a $W/compile-restart.txt && bad "$v 旧的那次没清掉" || ok "$v 新的一次锁屏从头记"
    grep -q 'CLK=$1; CRW_N=0' $C && ok "$v 锁屏时计数归零" || bad "$v 锁屏时没归零"
    awk '/compile_restart_why "\$2"; adb_sh "am force-stop/ { f = 1 } END { exit !f }' $C && ok "$v 停掉之前先记" || bad "$v 顺序不对"
    grep -q 'compile-restart.txt.*compile-restart.txt"' host/boot/lib/mini-diag.sh && ok "$v 进诊断包" || bad "$v 没进诊断包"
    rm -f "$D"/*; rmdir "$D"
done
exit $fail
