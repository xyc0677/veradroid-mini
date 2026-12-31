#!/bin/sh
# 256 MB 机型（KT2 / PW2）不建交换文件，以前留下的（含写了一半的）要删掉；还开着的不动
set -eu
D=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for m in kt2 pw2; do grep -q '^SWAPFILE_MB=0\b' "$D/host/models/$m.conf" || { echo "FAIL: $m 还会建交换文件"; exit 1; }; done
sed -n '/^swapfile_mb() {/,/^}/p; /^swapfile_on() {/,/^}/p' "$D/host/boot/lib/memory.sh" | sed "s#/proc/swaps#$T/swaps#g" > "$T/f.sh"
t() { echo "$*" >> "$T/log"; }
. "$T/f.sh"
SYS=$T/sys; W=$T; SWAPFILE_MB=0; mkdir -p "$SYS"; printf 'Filename Type Size Used Priority\n/dev/zram0 partition 1 0 100\n' > "$T/swaps"
echo half > "$SYS/vdswap.img"; swapfile_on
[ ! -e "$SYS/vdswap.img" ] || { echo "FAIL: 旧文件没删"; exit 1; }
grep -q "old file removed" "$T/log" || { echo "FAIL: 没记日志"; exit 1; }
echo on > "$SYS/vdswap.img"; echo "/vdswap.img file 262140 0 10" >> "$T/swaps"; swapfile_on
[ -e "$SYS/vdswap.img" ] || { echo "FAIL: 删了还开着的交换文件"; exit 1; }
SYS=; swapfile_on
echo "PASS swapfile_off_test"
