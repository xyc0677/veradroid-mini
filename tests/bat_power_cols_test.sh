#!/bin/sh
# 电量记录的 ma= / mv= / cc= / ocv= 四列（energy.sh bat_power_cols，调研第 58 轮；#626 #624）。
# 用假的 power_supply 目录和假的内核日志：微单位（4.9 / 5.15 内核）、毫单位（3.0 内核）、读不到时不写、
# 电量计校正只在“上一行以来新出现”时标 ocv=1；休眠掉电那一行带上库仑计。
cd "$(dirname "$0")/.." || exit 1
fail=0
for l in mini; do
    T=$(mktemp -d); mkdir -p "$T/psy/bd71827_bat" "$T/psy/usb" "$T/w"
    echo USB > "$T/psy/usb/type"
    echo Battery > "$T/psy/bd71827_bat/type"
    run() { W="$T/w" VD_PSY="$T/psy" VD_DMESG="cat $T/dmesg" LOG="$T/log" sh -c 't() { echo "[t] $*"; }; vd_timeout() { shift; "$@"; }; . "$1"; shift; "$@"' sh "host/boot/lib/energy.sh" "$@"; }
    chk() { [ "$2" = "$3" ] || { echo "FAIL($l) $1: 得到 [$2]，应为 [$3]"; fail=1; }; }
    # 4.9 / 5.15：微伏、微安；库仑计在内核日志里（高 16 位是毫安时）
    echo 3858000 > "$T/psy/bd71827_bat/voltage_now"; echo -110223 > "$T/psy/bd71827_bat/current_now"; echo 632000 > "$T/psy/bd71827_bat/charge_now"
    printf '%s\n' '[  100.000001] bd71827-power bd71827-power.4.auto: clamp_soc:56, curr:-90000, vbat:3860000, cc:0x2800000' \
                  '[  130.000002] bd71827-power bd71827-power.4.auto: clamp_soc:56, curr:-110223, vbat:3858000, temp:25, cc:0x2786604' > "$T/dmesg"
    chk "微单位" "$(run bat_power_cols)" " ma=-110 mv=3858 cc=632"
    # 电量计校正：第一次见到只记下、不标；之后新出现的才标；没有新的不再标
    echo '[  200.500000] bd71827-power: relaxed_ocv:3815000, bcap:455, soc:408[0.1%], coulomb_cnt:0x1c70000' >> "$T/dmesg"
    chk "第一次见到校正" "$(run bat_power_cols)" " ma=-110 mv=3858 cc=632"
    echo '[  900.250000] bd71827-power: relaxed_ocv:3800000, bcap:440, soc:400[0.1%], coulomb_cnt:0x1b80000' >> "$T/dmesg"
    echo '[  910.000000] bd71827-power bd71827-power.4.auto: clamp_soc:40, curr:-8000, vbat:3801000, cc:0x1b80123' >> "$T/dmesg"
    chk "新的校正" "$(run bat_power_cols)" " ma=-110 mv=3858 cc=440 ocv=1"
    chk "没有新的校正" "$(run bat_power_cols)" " ma=-110 mv=3858 cc=440"
    # 驱动隔一会儿又打一行内容相同的校正（只有时间不一样）：不算新的校正（走查 2.0.205b：4.9 的驱动约每 10 秒一行，每行都被标上了）
    echo '[  960.250000] bd71827-power: relaxed_ocv:3800000, bcap:440, soc:400[0.1%], coulomb_cnt:0x1b80000' >> "$T/dmesg"
    chk "同样内容的校正" "$(run bat_power_cols)" " ma=-110 mv=3858 cc=440"
    # 3.0 内核：节点已经是毫伏 / 毫安 / 毫安时，内核日志里没有库仑计
    echo 3900 > "$T/psy/bd71827_bat/voltage_now"; echo -85 > "$T/psy/bd71827_bat/current_now"; echo 1200 > "$T/psy/bd71827_bat/charge_now"
    : > "$T/dmesg"; rm -f "$T/w/bat.ocv"
    chk "毫单位" "$(run bat_power_cols)" " ma=-85 mv=3900 cc=1200"
    # 电流节点读不到 / 是垃圾：不写 ma=
    echo "n/a" > "$T/psy/bd71827_bat/current_now"; rm -f "$T/psy/bd71827_bat/charge_now"
    chk "没有电流" "$(run bat_power_cols)" " mv=3900"
    # 没有电池节点：什么都不写
    rm -rf "$T/psy/bd71827_bat"
    chk "没有电池" "$(run bat_power_cols)" ""
    # 休眠掉电那一行：冻结前后库仑计相减
    mkdir -p "$T/psy/bd71827_bat"; echo Battery > "$T/psy/bd71827_bat/type"; echo 3858000 > "$T/psy/bd71827_bat/voltage_now"
    echo '[  100.000001] bd71827-power: curr:-90000, vbat:3860000, cc:0x2800000' > "$T/dmesg"
    out=$(DRAIN_RECHECK_S=0 W="$T/w" VD_PSY="$T/psy" VD_DMESG="cat $T/dmesg" DM="$T/dmesg" sh -c '
        t() { echo "[t] $*"; }; vd_timeout() { shift; "$@"; }
        . "$1"
        bat_level() { cat "$W/lvl"; }; bat_charging() { return 1; }
        echo 80 > "$W/lvl"; drain_mark
        set -- $(cat "$W/drain.mark"); echo "$(( $1 - 3600 )) $2 $3 $4" > "$W/drain.mark"
        echo "[ 3700.000001] bd71827-power: curr:-9000, vbat:3800000, cc:0x2360000" >> "$DM"
        echo 70 > "$W/lvl"; drain_check' sh "host/boot/lib/energy.sh" 2>&1)
    case "$out" in *"battery 80 -> 70"*"coulomb counter 640 -> 566 mAh (7"[34]" mA average)"*) ;; *) echo "FAIL($l) 休眠掉电行没有库仑计：$out"; fail=1 ;; esac
    grep -q '\$(bat_env_cols)\$(bat_power_cols)\$(bat_cpu_freq)' "host/boot/lib/energy.sh" || { echo "FAIL($l): bat_log 没有写这几列"; fail=1; }
    rm -rf "$T"
done
[ "$fail" = 0 ] && echo "bat-power-cols-test: PASS"
exit $fail
