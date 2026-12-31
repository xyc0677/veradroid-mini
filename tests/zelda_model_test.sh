#!/bin/sh
# #783：Oasis 2 / 3 的设备树一样，要靠序列号里的机型码、背光芯片分清；以前只看内核命名空间，老固件的 Oasis 3 被当成 Oasis 2，冷暖光调不了。
R=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; fail=0
sed -n '/^zelda_sub() {/,/^}/p' "$R/host/boot/lib/settings.sh" > $T/z.sh; [ -s $T/z.sh ] || { echo "FAIL: no zelda_sub"; exit 1; }
c() { # 说明 序列号 背光名 有没有命名空间 期望
    rm -rf $T/bl $T/ns; mkdir $T/bl; printf '%s' "$2" > $T/usid; [ -z "$3" ] || mkdir $T/bl/$3; [ "$4" = 0 ] || : > $T/ns
    g=$(VD_USID=$T/usid VD_BLDIR=$T/bl VD_NSPID=$T/ns sh -c ". $T/z.sh; zelda_sub"); [ "$g" = "$5" ] || { echo "FAIL $1: $g, want $5"; fail=1; }; }
c "老固件 KO3（没有命名空间）" G000WM0000000000 "" 0 ko3
c "KO3 另一个机型码" G0011L0000000000 max77796-bl 0 ko3
c "KO2 新固件（有命名空间）" G000P80000000000 "" 1 oa2
c "机型码不认识，看背光：KO3" G000ZZ0000000000 lm3697-bl0 0 ko3
c "机型码不认识，看背光：KO2" G000ZZ0000000000 max77796-bl 1 oa2
c "都不认识：有命名空间按 KO3" "" "" 1 ko3
c "都不认识：没有命名空间按 KO2" "" "" 0 oa2
grep -q '_ms=$(zelda_sub)' "$R/host/boot/lib/settings.sh" || { echo "FAIL: model_sub does not use zelda_sub"; fail=1; }
# 其它几处（安装 / 修复 / 管理脚本）不能再只看命名空间
for f in installer/bootstrap-mini.sh installer/VeraDroid-Mini-Repair.sh host/boot/repair/VeraDroid-Mini-Repair.sh; do grep -q 'lm3697-bl0' "$R/$f" && grep -q '11L|0WL|0WM' "$R/$f" || { echo "FAIL: $f still tells Oasis 2 / 3 apart by namespaces only"; fail=1; }; done
[ $fail = 0 ] && echo "zelda model: ok"; exit $fail
