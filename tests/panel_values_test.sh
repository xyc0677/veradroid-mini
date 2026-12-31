#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# 面板数值三条反馈（#432 对比度、#434 极速面板亮度数值）：
#  1. #432 宿主：全局 settings.conf 里有 KFB_CONTRAST 时，应用自己的设置（settings.apps / 内置推荐）里的 KFB_CONTRAST 不再写进
#     settings.app（否则 settings_load 最后读它，盖住面板改的全局值：显示桥用应用那份，面板显示全局值）；全局没有时照旧用应用的
#  2. #432 面板：ContrastPending（有 JDK 时跑 tests-jvm/ContrastPendingTest）；MiniPanelActivity 用它、改完核对 / 重发；versionCode ≥ 32
#  3. #434 极速面板（tools/minipanel/vdminipanel.c）：前光 / 暖光中间一格显示数值，lipc 读 flIntensity / currentAmberLevel，点了按 ±2 更新
# 用法：sh tests/panel_values_test.sh   全过返回 0
cd "$(dirname "$0")/.." || exit 2
REPO_DIR=$(pwd)
fail=0
F() { echo "FAIL $*"; fail=1; }
M=android/MiniStub
S=$M/src/com/veradroid/mini
P=$S/MiniPanelActivity.java
C=tools/minipanel/vdminipanel.c

# --- 1. 宿主 appprof_fg
run_fg() { # $1 = settings.conf 内容  -> 输出 settings.app
    T=$(mktemp -d /tmp/panelval.XXXXXX)
    mkdir -p $T/w $T/x/ctl $T/sys $T/vd/boot
    cp host/boot/appprofiles.conf $T/vd/boot/
    printf '%s\n' "$1" > $T/sys/settings.conf
    printf 'com.tencent.weread.eink KFB_CONTRAST=1.2;KFB_SMOOTH=3;KFB_SCROLLDU=250\n' > $T/sys/settings.apps
    T=$T REPO_DIR=$REPO_DIR sh -c '
        W=$T/w X=$T/x SYS=$T/sys VD=$T/vd LOG=/dev/null
        . "$REPO_DIR/host/boot/lib/appprof.sh"
        t() { :; }; mem_fg() { :; }; appprof_ack() { :; }; appprof_density_fg() { :; }; appprof_topgap_fg() { :; }
        appprof_send() { :; }; alive() { return 1; }
        appprof_publish >/dev/null 2>&1
        appprof_fg com.tencent.weread.eink >/dev/null 2>&1
        cat $SYS/settings.app 2>/dev/null'
    rm -rf "$T"
}
out=$(run_fg 'KFB_CONTRAST=1.6')
case "$out" in *KFB_CONTRAST*) F "#432: global KFB_CONTRAST set, app KFB_CONTRAST must be dropped: $out" ;; esac
case "$out" in *KFB_SCROLLDU=250*) ;; *) F "#432: other app keys must stay: $out" ;; esac
out=$(run_fg 'KFB_FLASH=10')
case "$out" in *KFB_CONTRAST=1.2*) ;; *) F "#432: without a global KFB_CONTRAST the app value must stay: $out" ;; esac

# --- 2. 面板
grep -q 'ContrastPending.shown(' $P || F "#432: MiniPanelActivity does not use ContrastPending.shown in loadState"
grep -q 'contrastVerifyTask, 6000L' $P || F "#432: no verify after a contrast change"
grep -q 'sContrastPending = contrast;' $P || F "#432: pending contrast not remembered across panel re-opens"
grep -q 'android:versionCode="\(3[2-9]\|[4-9][0-9]\)"' $M/AndroidManifest.xml || F "MiniStub versionCode must be >= 32"
JAVAC=javac; JAVA=java
for d in /opt/homebrew/opt/openjdk/bin /usr/local/opt/openjdk/bin; do [ -x $d/javac ] && { JAVAC=$d/javac; JAVA=$d/java; }; done
if "$JAVAC" -version >/dev/null 2>&1 && "$JAVA" -version >/dev/null 2>&1; then
    T=$(mktemp -d /tmp/panelval.XXXXXX)
    "$JAVAC" -encoding UTF-8 -nowarn -d $T $S/ContrastPending.java $M/tests-jvm/com/veradroid/mini/ContrastPendingTest.java 2>&1 | grep -v '^Note'
    "$JAVA" -cp $T com.veradroid.mini.ContrastPendingTest || F "ContrastPendingTest"
    rm -rf "$T"
else
    echo "SKIP ContrastPendingTest (no JDK)"
fi

# --- 3. 极速面板数值
grep -q 'lipc_powerd_int("flIntensity")' $C || F "#434: vdminipanel does not read flIntensity"
grep -q 'lipc_powerd_int("currentAmberLevel")' $C || F "#434: vdminipanel does not read currentAmberLevel"
grep -q '"亮度"' $C || F "#434: brightness value label missing"
grep -q 'strcmp(selected_cmd, "value") == 0' $C || F "#434: tapping the value cell must not close the panel"
grep -q 'light_step_value(fl_cur' $C || F "#434: value not updated after fl_up / fl_down"
grep -q 'native_panel_fl_step "$(native_panel_light_step)"' host/boot/lib/nativepanel.sh \
    && grep -q 'pcfg_resolve_light_step(' $C \
    && grep -q 'light_step : -light_step' $C \
    || F "#434/#490: host native_panel_light_step and vdminipanel light_step must stay in sync"

[ "$fail" = 0 ] && echo "panel_values_test OK"
exit $fail
