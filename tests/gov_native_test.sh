#!/bin/sh
# 退出后的调速器检查（#557 / #560）：内核除了 performance 没有别的可选时不算“没恢复”；有别的可选才改回去
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
for C in host/boot/lib/common.sh host/pw6/boot/lib/common.sh host/k49/boot/lib/common.sh host/legacy/boot/lib/common.sh; do
    [ -f "$C" ] || continue
    T=$(mktemp -d); mkdir -p $T/cpu/cpu0/cpufreq
    awk '/_uc_cpud=\$\{UC_CPUFREQ_DIR:-/ { on = 1 } on { print } on && /uc_pwr="\$uc_pwr gov=\$uc_gov0"/ { exit }' "$C" > $T/blk.sh
    [ -s $T/blk.sh ] || { bad "$C: block not found"; rm -rf $T; continue; }
    run() { # $1 当前调速器 $2 可选列表 $3 写入是否生效(1/0)
        echo "$1" > $T/cpu/cpu0/cpufreq/scaling_governor; printf '%s\n' "$2" > $T/cpu/cpu0/cpufreq/scaling_available_governors
        [ "$3" = 0 ] && chmod 444 $T/cpu/cpu0/cpufreq/scaling_governor || chmod 644 $T/cpu/cpu0/cpufreq/scaling_governor
        UC_CPUFREQ_DIR=$T/cpu sh -c "uc_bad=; uc_fixed=; uc_pwr=; . $T/blk.sh 2>/dev/null; echo \"bad=[\$uc_bad] fixed=[\$uc_fixed] now=\$(cat $T/cpu/cpu0/cpufreq/scaling_governor)\""; chmod 644 $T/cpu/cpu0/cpufreq/scaling_governor; }
    r=$(run performance "performance" 1); [ "$r" = "bad=[] fixed=[] now=performance" ] && ok "$C: only performance available: native, left alone, not reported" || bad "$C: only-performance: $r"
    r=$(run performance "performance powersave userspace" 1); [ "$r" = "bad=[] fixed=[] now=performance" ] && ok "$C: performance / powersave / userspace only: left alone" || bad "$C: no-dynamic: $r"
    r=$(run performance "interactive ondemand performance" 1); [ "$r" = "bad=[] fixed=[ cpufreq(cpu0)=performance->ondemand] now=ondemand" ] && ok "$C: ondemand available: repaired" || bad "$C: repair: $r"
    r=$(run performance "interactive performance" 1); [ "$r" = "bad=[] fixed=[ cpufreq(cpu0)=performance->interactive] now=interactive" ] && ok "$C: interactive available: repaired" || bad "$C: interactive: $r"
    r=$(run ondemand "ondemand performance" 1); [ "$r" = "bad=[] fixed=[] now=ondemand" ] && ok "$C: already normal: nothing to do" || bad "$C: normal: $r"
    if [ "$(id -u)" != 0 ]; then
        r=$(run performance "ondemand performance" 0); [ "$r" = "bad=[ cpufreq(cpu0)=performance] fixed=[] now=performance" ] && ok "$C: an alternative exists but cannot be written: still reported" || bad "$C: stuck: $r"
    fi
    rm -rf $T
done
[ $fail = 0 ] && echo "gov-native-test: PASS" || { echo "gov-native-test: FAIL"; exit 1; }
