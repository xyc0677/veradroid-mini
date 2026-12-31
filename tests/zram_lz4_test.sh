#!/bin/sh
# 3.x 的 lz4 zram：boot/kmod/extra 里必须是第 2 版（按字读写；第 1 版逐字节拼，不比 lzo 快），kmod_zram_lz4_late 只在该提醒时提醒
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
X=host/boot/kmod/extra
for k in 3.0.35-lab126 3.0.35-lab126/kv-565 3.0.35-lab126/pw2-5451 3.10.53-lab126/kt3-5162; do
    LC_ALL=C grep -aq 'vd_lz4_build=2' $X/$k/zram.ko 2>/dev/null && ok "$k: word-access build" || bad "$k: old or missing lz4 zram.ko"
done
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
sed -n '/^kmod_zram_lz4_late() {/,/^}/p' host/boot/lib/kmod.sh > "$T/f.sh"
grep -q kmod_zram_lz4_late "$T/f.sh" || bad "kmod_zram_lz4_late missing"
echo "[lzo]" > "$T/lzo"; echo "lzo [lz4]" > "$T/lz4"
run() { KREL=$1 ZRAM_LZ4=$2 KZL_ALG=$3 sh -c 'uname() { echo $KREL; }; t() { echo "$*"; }; . '"$T"'/f.sh; kmod_zram_lz4_late'; }
[ -n "$(run 3.0.35-lab126 1 $T/lzo)" ] && ok "lzo module loaded, ZRAM_LZ4=1: tells to restart" || bad "no hint"
[ -n "$(run 3.0.35-lab126 1 $T/none)" ] && ok "stock module without comp_algorithm: tells to restart" || bad "no hint for the stock module"
[ -z "$(run 3.0.35-lab126 1 $T/lz4)" ] && ok "lz4 module loaded: silent" || bad "hint although lz4 is there"
[ -z "$(run 3.0.35-lab126 0 $T/lzo)" ] && ok "ZRAM_LZ4=0: silent" || bad "hint although off"
[ -z "$(run 4.1.15-lab126 1 $T/lzo)" ] && ok "4.1 kernel: silent" || bad "hint on 4.1"
[ $fail = 0 ] && echo "zram_lz4_test: PASS" || { echo "zram_lz4_test: FAIL"; exit 1; }
