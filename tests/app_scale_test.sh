#!/bin/sh
# 面板“显示大小”（APP_SCALE，反馈 #414 / #415 / #416 KPW5 字太小）在电脑上跑一遍宿主一侧（host/boot/lib/appprof.sh appdpi_*、settings.sh）：
#  1. 百分比 × 系统密度（LCD_DENSITY > build.prop > 300）；标准 / 不认识的值 = 不改
#  2. 带 ro.vd.oec 的镜像：appoec 里单应用那一行换上 OEC_DPI，内置的 OEC_FLING 等保留；标准时没有 OEC_DPI
#  3. settings_apply 只收 0 / 87 / 113 / 127 / default
#  4. 面板关上（appdpi）：和微信读书启动时的值不一样才重开（force-stop + 拉起），冻着 / 一样时什么都不做
#  5. 没有 OEC 的镜像（Mini pw6）：单应用要的全局密度 = 设置的值；返回 Kindle 冻结前不复原
#  6. 面板（MiniPanelActivity）：档位轮换、关面板时发 appdpi、写的是 APP_SCALE
# 用法：sh tests/app_scale_test.sh   全过返回 0
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
run_case() { # 名字
    T=$(mktemp -d); mkdir -p $T/w $T/x/ctl $T/x/home $T/sys $T/vd/boot $T/vd/models $T/r/system
    cp "$REPO_DIR/host/boot/appprofiles.conf" $T/vd/boot/
    CASE=$1 T=$T REPO_DIR=$REPO_DIR sh -c '
        W=$T/w X=$T/x SYS=$T/sys VD=$T/vd R=$T/r LOG=/dev/null
        . "$REPO_DIR/host/boot/lib/settings.sh"
        . "$REPO_DIR/host/boot/lib/appprof.sh"
        CALLS=$T/calls; : > $CALLS
        t() { :; }
        alive() { case "$1" in *relaunch.pid) return 1 ;; esac; return 0; }
        adb_sh_t() { echo "adb $2" >> $CALLS; }
        adb_sh() { echo "adb $1" >> $CALLS; }
        epd_send() { :; }; epd_send_lines() { :; }; epd_send_scroll() { :; }
        rotate_apply() { :; }; rot_deg() { echo 0; }; dns_apply() { :; }
        settings_publish() { :; }; mem_fg() { :; }; appprof_ack() { :; }
        appprof_wm() { echo "wm $*" >> $CALLS; echo "Result: Parcel(00000000 0000012c)"; }
        apply_lines() { printf "%s\n" "$@" > $X/home/settings.new; settings_apply >/dev/null 2>&1; wait; }
        ok() { echo "PASS $CASE"; }; bad() { echo "FAIL $CASE: $*"; }
        SINGLE_APP=com.tencent.weread.eink
        echo "ro.sf.lcd_density=300" > $R/system/build.prop
        case "$CASE" in
        want)
            r=""
            APP_SCALE=0;   r="$r[$(appdpi_want)]"
            APP_SCALE=113; r="$r[$(appdpi_want)]"
            APP_SCALE=127; r="$r[$(appdpi_want)]"
            APP_SCALE=87;  r="$r[$(appdpi_want)]"
            APP_SCALE=150; r="$r[$(appdpi_want)]"
            APP_SCALE=113; LCD_DENSITY=212; r="$r[$(appdpi_want)]"; LCD_DENSITY=
            rm -f $R/system/build.prop; r="$r[$(appdpi_want)]"
            if [ "$r" = "[][339][381][261][][240][339]" ]; then ok; else bad "$r"; fi ;;
        oec_publish)
            echo "ro.vd.oec=2" >> $R/system/build.prop
            APP_SCALE=113; appprof_oec_publish
            l=$(awk -v p=$SINGLE_APP "\$1 == p" $X/appoec)
            APP_SCALE=0; appprof_oec_publish
            l0=$(awk -v p=$SINGLE_APP "\$1 == p" $X/appoec)
            other=$(awk "\$1 == \"com.tencent.weread\"" $X/appoec)
            case "$l|$l0|$other" in
                *"OEC_FLING=1"*"OEC_DPI=339|"*OEC_FLING=1*) case "$l0$other" in *OEC_DPI*) bad "l0=$l0 other=$other" ;; *) ok ;; esac ;;
                *) bad "l=$l l0=$l0" ;;
            esac ;;
        oec_publish_noline)
            echo "ro.vd.oec=2" >> $R/system/build.prop
            SINGLE_APP=com.example.reader; APP_SCALE=127; appprof_oec_publish
            if grep -qx "com.example.reader OEC_DPI=381" $X/appoec; then ok; else bad "$(cat $X/appoec)"; fi ;;
        apply_keys)
            : > $SYS/settings.conf
            apply_lines APP_SCALE=113; k1=$(grep "^APP_SCALE=" $SYS/settings.conf)
            apply_lines APP_SCALE=150; k2=$(grep "^APP_SCALE=" $SYS/settings.conf)
            apply_lines APP_SCALE=default; k3=$(grep "^APP_SCALE=" $SYS/settings.conf)
            if [ "$k1" = APP_SCALE=113 ] && [ "$k2" = APP_SCALE=113 ] && [ -z "$k3" ]; then ok; else bad "k1=$k1 k2=$k2 k3=$k3"; fi ;;
        restart)
            echo "ro.vd.oec=2" >> $R/system/build.prop
            : > $SYS/settings.conf; APP_SCALE=0; appdpi_mark
            appdpi_apply; n0=$(grep -c "^adb" $CALLS)                       # 没改：不重开
            echo APP_SCALE=113 > $SYS/settings.conf; APP_SCALE=0            # 这个 shell 里的 APP_SCALE 还是旧的
            : > $W/frozen; appdpi_apply; n1=$(grep -c "^adb" $CALLS); rm -f $W/frozen   # 冻着：不动
            appdpi_apply; wait
            run=$(cat $W/appdpi.run)
            if [ "$n0" = 0 ] && [ "$n1" = 0 ] && grep -q "^adb am force-stop com.tencent.weread.eink$" $CALLS &&
               grep -q "^adb monkey -p com.tencent.weread.eink " $CALLS && [ "$run" = 339 ] &&
               grep -q "^com.tencent.weread.eink .*OEC_DPI=339" $X/appoec; then
                : > $CALLS; appdpi_apply; wait
                if grep -q "^adb" $CALLS; then bad "restarted twice"; else ok; fi
            else bad "n0=$n0 n1=$n1 run=$run $(tr "\n" ";" < $CALLS)"; fi ;;
        no_oec)
            APP_SCALE=113
            w=$(appprof_density_want $SINGLE_APP); h=$(appprof_density_want home)
            echo 339 > $W/density.cur
            appprof_density_reset
            kept=$(cat $W/density.cur 2>/dev/null)
            APP_SCALE=0; appprof_density_reset; gone=$(cat $W/density.cur 2>/dev/null)
            if [ "$w" = 339 ] && [ -z "$h" ] && [ "$kept" = 339 ] && [ -z "$gone" ]; then ok; else bad "want=$w home=$h kept=$kept gone=$gone"; fi ;;
        oec_no_global)
            echo "ro.vd.oec=2" >> $R/system/build.prop
            APP_SCALE=113; w=$(appprof_density_want $SINGLE_APP)
            if [ -z "$w" ]; then ok; else bad "global density $w on an OEC image"; fi ;;
        esac
    ' > $T/res 2>&1
    grep -E "^(PASS|FAIL)" $T/res || { echo "FAIL $1 (no result)"; tail -5 $T/res; }
    grep -q "^PASS" $T/res && PASS=$((PASS + 1)) || FAIL=$((FAIL + 1))
    rm -rf "$T"
}
for c in want oec_publish oec_publish_noline apply_keys restart no_oec oec_no_global; do run_case $c; done

# 面板一侧（静态检查 + 有 javac 时跑档位轮换）
MP="$REPO_DIR/android/MiniStub/src/com/veradroid/mini/MiniPanelActivity.java"
ck() { if eval "$2"; then echo "PASS $1"; PASS=$((PASS + 1)); else echo "FAIL $1"; FAIL=$((FAIL + 1)); fi; }
ck panel_setting 'grep -q "applySetting(\"APP_SCALE\"" "$MP"'
ck panel_close_cmd 'awk "/private void sendCloseClean/,/^    }/" "$MP" | grep -q "sendCmd(\"appdpi\")"'
ck panel_steps 'grep -q "APP_SCALE_STEPS = {0, 113, 127, 87}" "$MP"'
ck host_cmd 'grep -q "appdpi)  type appdpi_apply" "$REPO_DIR/host/boot/lib/cmd.sh"'
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
    J=$(mktemp -d); mkdir -p $J/src
    { echo "public class S {"
      awk "/static final int\[\] APP_SCALE_STEPS/,/^    }$/" "$MP" | sed "s/^    //"
      echo "  public static void main(String[] a) { int v = 0; StringBuilder b = new StringBuilder(); for (int i = 0; i < 5; i++) { b.append(appScaleName(v)).append(','); v = nextAppScale(v); } b.append(nextAppScale(55)); System.out.println(b); } }"; } > $J/src/S.java
    if javac -encoding UTF-8 -d $J $J/src/S.java 2>$J/err; then
        out=$(java -cp $J S 2>&1)
        ck panel_cycle '[ "$out" = "标准,大,特大,小,标准,113" ]'
        [ "$out" = "标准,大,特大,小,标准,113" ] || echo "  got: $out"
    else echo "SKIP panel_cycle (javac failed: $(head -c 200 $J/err))"; fi
    rm -rf $J
else echo "SKIP panel_cycle (no javac)"; fi
echo "=== app_scale_test: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
