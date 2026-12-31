#!/bin/sh
# zt.sh <zram.ko>: lzo vs lz4 on /dev/zram0 with mixed data; read back and compare
KO=$1; Z=/sys/block/zram0
swapoff /dev/zram0 2>/dev/null; grep -q '^zram ' /proc/modules && { rmmod zram || { echo "FAIL: zram busy"; exit 1; }; }
insmod $KO num_devices=1 vd_lz4=1 || { echo "FAIL insmod"; exit 1; }
echo "comp_algorithm: $(cat $Z/comp_algorithm)"
# /var/tmp is a small tmpfs on some models (PW2: nothing fits, and an empty file "matches"): use the user partition when it is there
W=/mnt/base-us; [ -d $W ] || W=/var/tmp; df -k $W | tail -1
D=$W/zt.dat; rm -f $D $D.*
# ~40 MB: binaries (compressible), random (incompressible), zeros, text
i=0; while [ $i -lt 6 ]; do cat /bin/busybox /lib/libc.so.6 /usr/lib/libxml2.so* 2>/dev/null; i=$((i+1)); done > $D.a
dd if=/dev/urandom of=$D.b bs=1048576 count=6 2>/dev/null
dd if=/dev/zero of=$D.c bs=1048576 count=4 2>/dev/null
(dmesg; cat /proc/kallsyms | head -60000) > $D.d 2>/dev/null
cat $D.a $D.b $D.c $D.d | head -c 41943040 > $D; rm -f $D.a $D.b $D.c $D.d
SZ=$(wc -c < $D); SZ=$(( (SZ / 4096) * 4096 )); head -c $SZ $D > $D.x; mv $D.x $D
[ "$SZ" -ge 16777216 ] || { echo "FAIL: only $SZ bytes of test data"; rm -f $D; rmmod zram; exit 1; }
echo "data: $SZ bytes"
want=$(md5sum < $D | cut -d' ' -f1)
for alg in lzo lz4; do
  echo 1 > $Z/reset
  echo $alg > $Z/comp_algorithm || { echo "FAIL set $alg"; exit 1; }
  echo $((64 * 1048576)) > $Z/disksize
  t0=$(cut -d' ' -f1 /proc/uptime)
  dd if=$D of=/dev/zram0 bs=65536 2>/dev/null; sync
  t1=$(cut -d' ' -f1 /proc/uptime)
  [ "$(cat $Z/orig_data_size)" -gt 0 ] || echo "FAIL: nothing was written to zram"
  other=lz4; [ $alg = lz4 ] && other=lzo
  echo $other > $Z/comp_algorithm 2>/dev/null && echo "FAIL: algorithm changed after data was written"
  echo 3 > /proc/sys/vm/drop_caches
  got=$(head -c $SZ /dev/zram0 | md5sum | cut -d' ' -f1)
  t2=$(cut -d' ' -f1 /proc/uptime)
  echo "$alg: $(cat $Z/comp_algorithm) orig=$(cat $Z/orig_data_size) compr=$(cat $Z/compr_data_size) mem=$(cat $Z/mem_used_total) write=$(echo "$t0 $t1" | awk '{printf "%.2f", $2-$1}')s read=$(echo "$t1 $t2" | awk '{printf "%.2f", $2-$1}')s $( [ "$got" = "$want" ] && echo MATCH || echo MISMATCH)"
done
# as swap
echo 1 > $Z/reset; echo lz4 > $Z/comp_algorithm; echo $((64 * 1048576)) > $Z/disksize
mkswap /dev/zram0 >/dev/null && swapon /dev/zram0 && echo "swapon lz4 ok: $(grep zram0 /proc/swaps)"
swapoff /dev/zram0; echo 1 > $Z/reset; rmmod zram && echo rmmod-ok
rm -f $D
dmesg | grep -i "zram\|oops\|bug:" | tail -3
