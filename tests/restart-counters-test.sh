#!/bin/sh
# 看门狗“最多重启 N 次”的计数存在内存盘 $W 里，Kindle 不重启就一直在。每次启动 / 解冻都要清零，
# 否则累计用完上限以后那个辅助进程再也不会被拉起（#568：vdkaf 用完 5 次后电源键没反应）。
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
for h in mini; do
    V=host/boot/veradroid.sh; Wd=host/boot/lib/watchdog.sh
    # 看门狗里用到的每一个 *.restarts 计数，都必须出现在 veradroid.sh 的两处清零里（启动、解冻）
    for c in $(grep -o '\$W/[a-z]*\.restarts' $Wd | sort -u | sed 's/^\$W\///'); do
        n=$(grep -c "rm -f .*\\\$W/$c" $V)
        [ "$n" -ge 2 ] && ok "$h: $c reset on start and on thaw" || bad "$h: $c is never reset ($n places)"
    done
    sh -n $V || bad "$h: syntax"
done
[ $fail = 0 ] && echo "restart-counters-test: PASS" || { echo "restart-counters-test: FAIL"; exit 1; }
