#!/bin/sh
# 冻结后量一次待机电流（energy.sh standby_sample，freeze.sh 在后台调）。#690：在线更新以后待机电流从约 4 毫安变成约 67 毫安、
# 挂起里也照样耗，日志里看不出是哪样东西没关。
#  - 正常：记一行电流；偏高：把无线、无线省电、前光、负载一起记下；无线省电关着就打开、再量一次；
#  - 中途解冻 / 挂起过 / 在充电 / 关掉（STANDBY_SAMPLE_S=0）不记；3.0 内核的毫安单位也认。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
one() { # $1 = 标签  $2 = energy.sh  $3 = freeze.sh
    L=$1 E=$2 Z=$3
    grep -q 'type standby_sample >/dev/null 2>&1 && ( standby_sample ) </dev/null >>"${LOG:-/dev/null}" 2>&1 3>&- &' "$Z" || F "$L: freeze.sh must start the standby sample in the background"
    [ "$(grep -n 'standby_sample' "$Z" | head -1 | cut -d: -f1)" -lt "$(grep -n '&& drain_mark' "$Z" | head -1 | cut -d: -f1)" ] 2>/dev/null || F "$L: the sample starts in android_freeze, next to drain_mark"
    { echo "t() { echo \"\$*\" >> $T/log; }"; sed -n '/^bat_ma_now() {/,/^}/p;/^standby_frozen() {/,/^}/p;/^standby_sample() {/,/^}/p;/^standby_cpu_ticks() {/,/^}/p;/^standby_idle_snap() {/,/^}/p;/^standby_ma3() {/,/^}/p' "$E"; } > $T/f.sh
    grep -q '^standby_ma3() {' $T/f.sh && grep -q '^bat_ma_now() {' $T/f.sh || { F "$L: cannot extract the functions"; return; }
    run() { # 电流 电压 省电状态 [充电=1] [环境变量…]；输出日志
        rm -rf $T/w $T/psy $T/bl $T/net; mkdir -p $T/w $T/psy/ac $T/psy/bat $T/bl/fl0 $T/bl/fl1 $T/net/wlan0; : > $T/log
        case " $* " in *" SAVER=1 "*) : > $T/w/saver_frozen ;; *" SAVER=2 "*) ;; *) : > $T/w/frozen ;; esac
        echo 15000 > $T/psy/ac/voltage_now
        echo "$1" > $T/psy/bat/current_now; echo "$2" > $T/psy/bat/voltage_now
        echo 833 > $T/bl/fl0/actual_brightness; echo 1000 > $T/bl/fl1/actual_brightness; echo up > $T/net/wlan0/operstate
        echo "100.00 99" > $T/up; echo "0.10 0.2 0.3" > $T/la; echo "$3" > $T/ps
        echo "cpu 100 0 100 800 0 0 0 0 0 0" > $T/stat      # 量电流期间（sleep 0 的替身）换成下一份：忙 100 / 400 = 25%
        rm -rf $T/idle; mkdir -p $T/idle/state0 $T/idle/state3 $T/idle/state9   # 空闲档：WFI 这段时间多待 300 毫秒，dpidle 没进去过；state9 没有 time 不算
        echo WFI > $T/idle/state0/name; echo 1000000 > $T/idle/state0/time; echo "dpidle deep" > $T/idle/state3/name; echo 5000000 > $T/idle/state3/time; echo x > $T/idle/state9/name
        _c=${4:-0}; shift 4 2>/dev/null || shift $#
        env "$@" W=$T/w VD=$T/novd VD_PSY=$T/psy VD_BL=$T/bl VD_NETSYS=$T/net VD_UPTIME=$T/up VD_LOADAVG=$T/la STANDBY_GAP_S=0 STANDBY_RECHECK_S=0 VD_PROCSTAT=$T/stat VD_CPUIDLE=$T/idle CH=$_c PSF=$T/ps CUR=$T/psy/bat/current_now sh -c "
            sleep() { [ \"\$1\" = 0 ] && { echo 'cpu 150 0 150 1100 0 0 0 0 0 0' > $T/stat; echo 1300000 > $T/idle/state0/time; }; return 0; }
            bat_charging() { [ \$CH = 1 ]; }
            wifi_ps_state() { cat \$PSF; }
            wifi_ps_set() { echo \$1 > \$PSF; echo \"set \$1\" >> $T/log; echo -4000 > \$CUR; }
            . $T/f.sh; standby_sample" 2>$T/err
        [ -s $T/err ] && F "$L: stderr: $(head -2 $T/err)"
        cat $T/log
    }
    o=$(run -3663 4187000 on 0 STANDBY_SAMPLE_S=1)
    [ "$o" = "energy: standby current 3 mA 1s after freezing" ] || F "$L: normal standby current: [$o]"
    # 息屏冻结用的是另一个标记（saver_frozen），没有 frozen：照样要记（走查 12-27：只认 frozen，息屏后一行都没有）
    o=$(run -3663 4187000 on 0 STANDBY_SAMPLE_S=1 SAVER=1)
    [ "$o" = "energy: standby current 3 mA 1s after freezing" ] || F "$L: screen-saver freeze (saver_frozen only) must be sampled too: [$o]"
    o=$(run -67932 4184000 off 0 STANDBY_SAMPLE_S=1 SAVER=1 | tr '\n' '|')
    case "$o" in *"is high"*"|set on|energy: Wi-Fi power saving was off while frozen: switched on, standby current now 4 mA|") ;; *) F "$L: screen-saver freeze: high current is handled the same way: [$o]" ;; esac
    o=$(run -67932 4184000 on 0 STANDBY_SAMPLE_S=1 SAVER=2); [ -z "$o" ] || F "$L: neither marker (thawed): nothing: [$o]"
    o=$(run -67932 4184000 on 0 STANDBY_SAMPLE_S=1)
    [ "$o" = "energy: standby current 67 mA 1s after freezing is high (wifi=wlan0:up wifi_power_saving=on light=fl0:833,fl1:1000 load=0.10 cpu=25% idle_ms=WFI:300,dpidle:0)" ] || F "$L: high standby current with power saving on: [$o]"
    o=$(run -67932 4184000 off 0 STANDBY_SAMPLE_S=1 | tr '\n' '|')
    [ "$o" = "energy: standby current 67 mA 1s after freezing is high (wifi=wlan0:up wifi_power_saving=off light=fl0:833,fl1:1000 load=0.10 cpu=25% idle_ms=WFI:300,dpidle:0)|set on|energy: Wi-Fi power saving was off while frozen: switched on, standby current now 4 mA|" ] || F "$L: power saving left off: switch it on and measure again: [$o]"
    [ "$(cat $T/ps)" = on ] || F "$L: power saving must be on afterwards"
    o=$(run 67932 4184000 on 0 STANDBY_SAMPLE_S=1); case "$o" in *"standby current 67 mA"*"is high"*) ;; *) F "$L: kernels that report discharge as a positive number: [$o]" ;; esac
    o=$(run -67 4184 on 0 STANDBY_SAMPLE_S=1); case "$o" in *"standby current 67 mA"*"is high"*) ;; *) F "$L: milliamp units (3.0 kernel): [$o]" ;; esac
    o=$(run -67932 4184000 off 1 STANDBY_SAMPLE_S=1); [ -z "$o" ] || F "$L: charging: nothing: [$o]"
    o=$(run -67932 4184000 off 0 STANDBY_SAMPLE_S=0); [ -z "$o" ] || F "$L: switched off: nothing: [$o]"
    o=$(run -67932 4184000 off 0 STANDBY_SAMPLE_S=1 STANDBY_HIGH_MA=100); [ "$o" = "energy: standby current 67 mA 1s after freezing" ] || F "$L: threshold is adjustable: [$o]"
    # 中途解冻：等的时候把冻结记号拿掉
    rm -rf $T/w; mkdir -p $T/w; : > $T/w/frozen; : > $T/log; echo "100.00 9" > $T/up
    ( sleep 0.3 2>/dev/null || sleep 1; rm -f $T/w/frozen ) &
    W=$T/w VD=$T/novd VD_PSY=$T/psy VD_UPTIME=$T/up STANDBY_SAMPLE_S=2 sh -c "bat_charging() { false; }; . $T/f.sh; standby_sample"; wait
    [ -s $T/log ] && F "$L: thawed before the sample: nothing: [$(cat $T/log)]"
    # 中途挂起过：开机时间跳了一大截
    rm -rf $T/w; mkdir -p $T/w; : > $T/w/frozen; : > $T/log; echo "100.00 9" > $T/up
    ( sleep 0.3 2>/dev/null || sleep 1; echo "5000.00 9" > $T/up ) &
    W=$T/w VD=$T/novd VD_PSY=$T/psy VD_UPTIME=$T/up STANDBY_SAMPLE_S=2 sh -c "bat_charging() { false; }; . $T/f.sh; standby_sample"; wait
    [ -s $T/log ] && F "$L: suspended while waiting: nothing: [$(cat $T/log)]"
    # 读不到电流：不记
    rm -rf $T/psy; mkdir -p $T/psy/bat $T/w; : > $T/w/frozen; : > $T/log; echo "100.00 9" > $T/up
    W=$T/w VD=$T/novd VD_PSY=$T/psy VD_UPTIME=$T/up STANDBY_SAMPLE_S=1 STANDBY_GAP_S=0 sh -c "bat_charging() { false; }; . $T/f.sh; standby_sample"
    [ -s $T/log ] && F "$L: no current reading: nothing: [$(cat $T/log)]"
}
one mini host/boot/lib/energy.sh host/boot/lib/freeze.sh
[ $fail = 0 ] && echo "=== standby_sample_test: PASS ===" || { echo "=== standby_sample_test: FAIL ==="; exit 1; }
