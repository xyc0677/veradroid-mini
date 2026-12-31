#!/bin/sh
# KS3（1.8 GB、大屏）微信读书 OutOfMemoryError：堆上限 768m；1 GB / 小屏 / 关掉开关都仍是 512m，来回切能还原。
cd "$(dirname "$0")/.." || exit 2
T=$(mktemp -d) || exit 2; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
L=${HEAP_BIG_LIB:-host/boot/lib/memory.sh}
R=$T/r; SYS=$T/s; mkdir -p $R/system $SYS; PF=$R/system/build.prop
prop_sed_inplace() { sed -i "$1" "$2"; }
t() { :; }; single_app_active() { return 1; }
eval "$(sed "s|/proc/meminfo|$T/mem|g" "$L")"
heap_va_fix() { :; }; model_prop_fix() { :; }
run() { # 内存 机型 期望
    echo "MemTotal: $1 kB" > $T/mem; echo "$2" > $SYS/model; heap_fix
    [ "$(sed -n 's/^dalvik.vm.heapsize=//p' $PF)" = "$3" ] || fail "$1 kB $2 HEAP_BIG=${HEAP_BIG:-}: $(grep heapsize $PF), want $3"
}
printf 'dalvik.vm.heapgrowthlimit=128m\ndalvik.vm.heapsize=256m\n' > $PF
run 1865500 ks3 768m; run 1865500 ks3 768m
run 987000 ks 512m; run 1865500 ksc 768m
run 1865500 pw6 512m; run 1865500 ks2 768m
HEAP_BIG=0; run 1865500 ks3 512m
[ "$(grep -c heapsize $PF)" = 1 ] || fail "duplicate heapsize lines"
grep -q '^dalvik.vm.heapgrowthlimit=256m$' $PF || fail "growth limit changed"
echo "heap-big: ok"
