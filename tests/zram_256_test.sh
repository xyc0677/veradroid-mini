#!/bin/sh
# 256 MB 档的压缩内存不能扩到 256 MB（等于全部物理内存）：zram_grow 在内存 < 400 MB 时最多 160 MB
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
F=host/boot/lib/memory.sh
T=$(mktemp -d)
# 只取算大小的那几行出来跑（函数其余部分要动 /sys）
sed -n '/^zram_grow() {/,/^}/p' $F | sed -n '/want_mb=256/,/want=\$((want_mb/p' > $T/calc.sh
grep -q 'want_mb=160' $T/calc.sh || bad "no 160 MB cap for the 256 MB class"
calc() { mt=$1 ZRAM_MB=$2 sh -c ". $T/calc.sh; echo \$want_mb"; }
[ "$(calc 250000 512)" = 160 ] && ok "256 MB device, default setting: 160 MB" || bad "256 MB device got $(calc 250000 512)"
[ "$(calc 250000 128)" = 128 ] && ok "256 MB device, model file says 128: 128 MB" || bad "model file value ignored: $(calc 250000 128)"
[ "$(calc 250000 '')" = 160 ] && ok "256 MB device, no setting: 160 MB" || bad "empty setting: $(calc 250000 '')"
[ "$(calc 500000 512)" = 256 ] && ok "512 MB device unchanged: 256 MB" || bad "512 MB device got $(calc 500000 512)"
grep -q 'zram0 resized to ${want_mb}MB' $F && ok "log shows the real size" || bad "log still says 256MB"
rm -rf $T
[ $fail = 0 ] && echo "zram_256_test: PASS" || { echo "zram_256_test: FAIL"; exit 1; }
