#!/bin/sh
# 锁屏编译用几个线程：1 GB 全用 / 512 MB 双核两个 / 单核、256 MB 一个（12-28 实测 512 MB 上两个线程快 35 %，内存峰值不变）
cd "$(dirname "$0")/.." || exit 1
C=host/boot/lib/compile.sh; fail=0
eval "$(sed -n '/^compile_threads_free()/,/^}/p' $C)"; lowmem_ram() { [ "$_mt" -le 614400 ]; }
r=; for m in "1000000 4" "493000 2" "493000 1" "493000 4" "250000 2"; do set -- $m; _mt=$1; CPU_CORES=$2; r="$r[$(compile_threads_free)]"; done
[ "$r" = "[][2][1][2][1]" ] && echo "ok: 线程数" || { echo "FAIL: 线程数 $r"; fail=1; }
grep -q 'if \[ -n "\$CLK" \]; then thr=\$(compile_threads_free)' $C && echo "ok: 锁屏编译用它" || { echo "FAIL: 锁屏编译没用它"; fail=1; }
exit $fail
