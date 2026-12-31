#!/bin/sh
# 诊断包里的电源探测 kindle-power-probe.txt（energy.sh power_probe，调研第 58 轮）：用假的 /sys、/proc 跑三条线，
# 电池节点、空闲档、挂起统计都写出来，两次中断表相减只列涨了的；什么节点都没有时也不出错；三条线都接进了诊断收集。
cd "$(dirname "$0")/.." || exit 1
fail=0
for l in mini; do
    T=$(mktemp -d)
    mkdir -p "$T/proc" "$T/sys/class/power_supply/bd71827_bat" "$T/sys/devices/system/cpu/cpu0/cpuidle/state0" "$T/sys/devices/system/cpu/cpu0/cpuidle/state1" \
             "$T/sys/devices/system/cpu/cpu0/cpufreq/stats" "$T/sys/power/suspend_stats" "$T/w"
    echo "1234.56 999.00" > "$T/proc/uptime"
    printf 'POWER_SUPPLY_NAME=bd71827_bat\nPOWER_SUPPLY_CURRENT_NOW=-110223\nPOWER_SUPPLY_VOLTAGE_NOW=3858000\n' > "$T/sys/class/power_supply/bd71827_bat/uevent"
    echo WFI > "$T/sys/devices/system/cpu/cpu0/cpuidle/state0/name"; echo 111 > "$T/sys/devices/system/cpu/cpu0/cpuidle/state0/time"; echo 5 > "$T/sys/devices/system/cpu/cpu0/cpuidle/state0/usage"
    echo dpidle > "$T/sys/devices/system/cpu/cpu0/cpuidle/state1/name"; echo 222 > "$T/sys/devices/system/cpu/cpu0/cpuidle/state1/time"; echo 7 > "$T/sys/devices/system/cpu/cpu0/cpuidle/state1/usage"
    echo ondemand > "$T/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
    printf '600000 100\n1200000 50\n' > "$T/sys/devices/system/cpu/cpu0/cpufreq/stats/time_in_state"
    echo 3 > "$T/sys/power/suspend_stats/success"; echo "freeze mem" > "$T/sys/power/state"
    printf '           CPU0       CPU1\n 29:       1000        500   GIC  29 Edge      arch_timer\n 58:        200          0   GIC  58 Level     ttymxc0\n 77:         10          0   GIC  77 Level     quiet\nErr:          0\n' > "$T/proc/interrupts"
    # 第二次读到的中断表不一样：用一个会在第二次 cat 前改文件的 sleep
    out=$(W="$T/w" VD_SYSROOT="$T" PP_SLEEP=0 T="$T" sh -c '
        t() { :; }; vd_timeout() { shift; "$@"; }
        . "$1"
        sleep() { printf "           CPU0       CPU1\n 29:       1300        600   GIC  29 Edge      arch_timer\n 58:       1900          0   GIC  58 Level     ttymxc0\n 77:         10          0   GIC  77 Level     quiet\nErr:          0\n" > "$T/proc/interrupts"; }
        power_probe' sh "host/boot/lib/energy.sh" 2>&1)
    chk() { echo "$out" | grep -q "$1" || { echo "FAIL($l): 没有 $1"; echo "$out" | sed 's/^/    /' | head -30; fail=1; }; }
    chk '^uptime=1234.56 '
    chk 'POWER_SUPPLY_CURRENT_NOW=-110223'
    chk 'state1 name=dpidle .*time_us=222 usage=7'
    chk '^scaling_governor=ondemand'
    chk '^1200000 50'
    chk 'suspend_stats/success=3'
    chk '^1700 58: GIC 58 Level ttymxc0'
    chk '^400 29: GIC 29 Edge arch_timer'
    echo "$out" | grep -q ' 77: ' && { echo "FAIL($l): 没涨的中断也列出来了"; fail=1; }
    first=$(echo "$out" | sed -n '/^== interrupts/{n;p;}'); case "$first" in "1700 58:"*) ;; *) echo "FAIL($l): 中断增量没按大小排（第一行 $first）"; fail=1 ;; esac
    [ -z "$(ls "$T/w" 2>/dev/null)" ] || { echo "FAIL($l): 留下了临时文件"; fail=1; }
    # 什么节点都没有：不出错，只有几行标题
    E=$(mktemp -d); mkdir -p "$E/w"
    out2=$(W="$E/w" VD_SYSROOT="$E" PP_SLEEP=0 sh -c 't() { :; }; . "$1"; power_probe; echo "rc=$?"' sh "host/boot/lib/energy.sh" 2>&1)
    echo "$out2" | grep -q '^rc=0$' || { echo "FAIL($l): 没有节点时返回值不对：$out2"; fail=1; }
    n=$(grep -c 'type power_probe >/dev/null 2>&1 && power_probe > \$d/kindle-power-probe.txt' "host/boot/lib/watchdog.sh")
    [ "$n" = 1 ] || { echo "FAIL: host/boot/lib/watchdog.sh 没有采集 kindle-power-probe.txt（$n 处）"; fail=1; }
    rm -rf "$T" "$E"
done
[ "$fail" = 0 ] && echo "diag-power-probe-test: PASS"
exit $fail
