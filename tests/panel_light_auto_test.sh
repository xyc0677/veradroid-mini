#!/bin/sh
# #766：面板上的“自动亮度”。宿主只在真有光线传感器时报 haslightauto=1；面板按它决定显不显示；点按发 lightauto 0|1，手动调亮度时一起关掉。
R=$(cd "$(dirname "$0")/.." && pwd); P=$R/android/MiniStub/src/com/veradroid/mini/MiniPanelActivity.java; fail=0
n() { grep -qF -- "$2" "$1" || { echo "FAIL $3"; fail=1; }; }
n "$P" 'st.get("haslightauto")' "panel must read haslightauto"
n "$P" 'lightAutoRow.setVisibility(hasLight && hasLightAuto' "row only with a light sensor"
n "$P" 'KfbBridge.sendCmd("lightauto "' "button sends lightauto"
n "$P" 'if (lightAuto) { lightAuto = false;' "manual level switches the button off"
n "$R/host/boot/lib/status.sh" 'echo "haslightauto=1"' "status publishes haslightauto"
# 宿主命令：真的写 powerd，非法参数不理
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; L=$(grep -E '^ +lightauto\) ' "$R/host/boot/lib/cmd.sh"); [ -n "$L" ] || { echo "FAIL no lightauto command"; exit 1; }
{ echo 'vd_timeout() { shift; "$@"; }; lipc-set-prop() { echo "$*" >> $W/log; }; status_write() { :; }; a=$1; case lightauto in'; echo "$L"; echo 'esac'; } > $T/c.sh
W=$T; export W; : > $T/log; : > $T/fl.auto_off; bash $T/c.sh 1; [ -e $T/fl.auto_off ] && { echo "FAIL fl.auto_off kept"; fail=1; }
bash $T/c.sh 0; bash $T/c.sh x
[ "$(grep -c flAuto $T/log)" = 2 ] && grep -q 'flAuto 1' $T/log && grep -q 'flAuto 0' $T/log || { echo "FAIL commands: $(cat $T/log)"; fail=1; }
[ $fail = 0 ] && echo "PASS panel_light_auto"; exit $fail
