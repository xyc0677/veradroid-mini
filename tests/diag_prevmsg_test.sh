#!/bin/sh
# 诊断包带上重启前的 Kindle 系统日志里和崩溃有关的行（#654 / #659：KPW3 更新后程序接连出错、机器重启，重启后提交的诊断里
# 看不到出事那一刻）：最近八份带编号的轮转日志（含 .gz），只留匹配的行，每份最多 150 行；目录不在就不生成文件。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
D=host/boot/lib/mini-diag.sh
awk '/_md_kl=\$\{MD_KLOG:-\/var\/local\/log\}/ { on = 1 } on { print } on && /^    fi$/ { exit }' $D > $T/blk.sh
[ -s $T/blk.sh ] || { echo "FAIL cannot extract the block from $D"; exit 1; }
run() { rm -rf $T/st; mkdir -p $T/st; ( _md_stage=$T/st; MD_KLOG=$1; MD_KCUR=${2:-$T/nocur}; . $T/blk.sh ); }
run $T/nodir; [ ! -e $T/st/kindle-prev-messages.txt ] || F "no log dir: file must not be created"
mkdir -p $T/kl
printf 'a normal line\nkernel: Out of memory: Kill process 123 (cvm)\nbook title: secret\n' > $T/kl/messages_00000001_x
printf 'kernel: EXT4-fs error (device loop0)\nnothing here\n' > $T/kl/messages_00000002_y; gzip $T/kl/messages_00000002_y
i=0; while [ $i -lt 400 ]; do echo "cvm[1]: segfault pc: $i"; i=$((i + 1)); done > $T/kl/messages_00000003_z
# 更旧的 7 份（一共 10 份带编号的）：只读最近 8 份；messages_youngest / messages_oldest 是编号文件，不算日志
i=1; while [ $i -le 7 ]; do echo "kernel: panic old$i" > $T/kl/messages_0000000${i}_old; touch -t 2020010100$(printf %02d $i) $T/kl/messages_0000000${i}_old; i=$((i + 1)); done
echo "kernel: panic youngest" > $T/kl/messages_youngest; echo "kernel: panic oldest" > $T/kl/messages_oldest
run $T/kl; O=$T/st/kindle-prev-messages.txt
[ -s $O ] || { echo "FAIL no output file"; exit 1; }
grep -q '^=== ls ' $O || F "directory listing missing"
grep -q 'Out of memory: Kill process 123' $O || F "plain file: matching line missing"
grep -q 'EXT4-fs error' $O || F ".gz file: matching line missing"
grep -q 'a normal line\|book title\|nothing here' $O && F "unrelated lines leaked into the diagnostics"
[ "$(grep -c 'segfault pc' $O)" = 150 ] || F "noisy file not capped at 150 lines: $(grep -c 'segfault pc' $O)"
[ "$(grep -c '^=== .*/messages_[0-9]' $O)" = 8 ] || F "must read the 8 newest numbered files, read $(grep -c '^=== .*/messages_[0-9]' $O)"
grep -q 'panic old1$\|panic old2$' $O && F "the two oldest numbered files must not be read"
grep -q 'panic old7$' $O || F "the 8 newest include old7"
grep -q 'panic youngest\|panic oldest' $O && F "messages_youngest / messages_oldest are index files, not logs"
# 12-26：重启前最后的内核日志原样带上（只带内核行）；Kindle 自己的 Java 进程成片的同名同地址 segfault 只留 2 条
mkdir -p $T/k2
printf '261226:100001 [  100.000000] wlan: normal kernel line A\n261226:100002 cvm[5]: book title secret\n261226:100003 [  101.500000] mmc0: timeout waiting B\n' > $T/k2/messages_00000001_a
{ printf '261226:100100 [    0.000000] Linux version 3.0.35\n261226:100101 [    0.100000] normal boot line C\n'
  i=10; while [ $i -lt 20 ]; do echo "2612261002$i [   50.0000$i] pool-$i-thread- (41$i) segfault pc: 2b9dc970 addr:2aaba000" | sed 's/^261226/261226:/'; i=$((i + 1)); done
  printf '261226:100300 [   60.000000] ent.weread.eink (13158) segfault pc: 72db85fa addr:00000000\n261226:100301 [   61.000000] ent.weread.eink (13158) segfault pc: 72db85fb addr:00000000\n'; } > $T/k2/messages_00000002_b
touch -t 202612261001 $T/k2/messages_00000001_a; touch -t 202612261003 $T/k2/messages_00000002_b
run $T/k2
grep -q '这里重启过' $O || F "the reboot (kernel time back to 0) must be marked"
grep -q 'normal kernel line A' $O && grep -q 'timeout waiting B' $O || F "the last kernel lines before the reboot must be kept as they are (also across two files)"
grep -q 'book title secret\|normal boot line C' $O && F "only kernel lines before the reboot may be added, nothing else"
[ "$(grep -n 'timeout waiting B' $O | cut -d: -f1)" -gt "$(grep -n '这里重启过' $O | cut -d: -f1)" ] 2>/dev/null || F "the kept lines belong under the reboot marker"
[ "$(grep -c 'pool-.*segfault pc: 2b9dc970' $O)" = 2 ] || F "same thread pool + same pc: keep 2 lines, got $(grep -c 'pool-.*segfault pc: 2b9dc970' $O)"
grep -q '另有 8 行重复的 segfault' $O || F "the number of dropped duplicate segfault lines must be reported"
[ "$(grep -c 'ent.weread.eink (13158) segfault' $O)" = 2 ] || F "segfaults at different addresses are all kept"
# 刚重启完就提交：重启前的内核行在轮转文件里，内核时间回到 0 的那一行还只在没轮转的那一份里
rm -rf $T/k3; mkdir -p $T/k3
printf '%s\n' '120000:10 [ 5000.100000] last line before the hang X' '120001:10 [ 5001.200000] usb disconnect Y' > $T/k3/messages_00000031_20261227010000
printf '%s\n' '120500:10 [    0.000000] Booting Linux' '120501:10 [    0.500000] normal boot line Z' > $T/cur
run $T/k3 $T/cur
grep -q '这里重启过' $O && grep -q 'last line before the hang X' $O && grep -q 'usb disconnect Y' $O || F "a reboot that is only in the not yet rotated log must be marked too"
run $T/k3; grep -q '这里重启过' $O && F "without the current log there is no reboot to mark in this case"
[ $fail = 0 ] && echo "=== diag_prevmsg_test: PASS ===" || { echo "=== diag_prevmsg_test: FAIL ==="; exit 1; }
