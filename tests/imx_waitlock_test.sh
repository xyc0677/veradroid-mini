#!/bin/sh
# 老机型刷新兼容模式（EPD_IMX_WAITLOCK，#413）：Mini 里也要有——默认关、白名单、发布给面板、启动显示程序时带 / 不带环境变量、改了重启显示程序
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
S=host/boot/lib/settings.sh; C=host/boot/lib/container.sh
grep -q '^    EPD_IMX_WAITLOCK=0 ' $S && ok "general default off" || bad "default missing or not 0"
grep -q 'EPD_IMX_WAITLOCK=0|EPD_IMX_WAITLOCK=1|EPD_IMX_WAITLOCK=default) ;; EPD_IMX_WAITLOCK=\*) continue ;;' $S && ok "whitelist: only 0 / 1 / default" || bad "whitelist"
[ "$(grep -c 'for k in KFB_CONTRAST .* EPD_IMX_WAITLOCK; do' $S)" = 2 ] && ok "published to the panel and accepted from it" || bad "key lists: $(grep -c 'for k in KFB_CONTRAST .* EPD_IMX_WAITLOCK; do' $S)"
grep -q 'sa_wl_ch=0; grep -q .^EPD_IMX_WAITLOCK=. "\$sfile.upd"' $S && grep -q 'if \[ "\$sa_wl_ch" = 1 \] && alive \$W/epd.pid' $S && ok "changing it restarts the display bridge" || bad "no restart on change"
# 启动显示程序前的那一行：开 = 导出，关 = 一定不能留在环境里（显示程序只看变量在不在）
L=$(grep 'if \[ "\${EPD_IMX_WAITLOCK:-0}" = 1 \]; then export VD_EPD_IMX_WAITLOCK=1; else unset VD_EPD_IMX_WAITLOCK; fi' $C)
[ -n "$L" ] || bad "container.sh: export / unset line missing"
if [ -n "$L" ]; then
    r1=$(VD_EPD_IMX_WAITLOCK=stale EPD_IMX_WAITLOCK=0 sh -c "$L; echo \${VD_EPD_IMX_WAITLOCK-unset}")
    r2=$(EPD_IMX_WAITLOCK=1 sh -c "$L; echo \${VD_EPD_IMX_WAITLOCK-unset}")
    [ "$r1" = unset ] && ok "off: variable removed even if inherited" || bad "off leaves the variable: $r1"
    [ "$r2" = 1 ] && ok "on: variable exported" || bad "on: $r2"
    n1=$(grep -n 'unset VD_EPD_IMX_WAITLOCK' $C | head -1 | cut -d: -f1); n2=$(grep -n 'veradroid-epd run' $C | head -1 | cut -d: -f1)
    [ "$n1" -lt "$n2" ] && ok "set before the display bridge starts" || bad "set after the display bridge starts"
fi
strings host/bin/veradroid-epd 2>/dev/null | grep -q VD_EPD_IMX_WAITLOCK && ok "the display bridge binary knows the variable" || bad "veradroid-epd does not read VD_EPD_IMX_WAITLOCK"
grep -q 'if (isImxEpdc()) {' android/MiniStub/src/com/veradroid/mini/MiniPanelActivity.java && grep -q 'applySetting("EPD_IMX_WAITLOCK"' android/MiniStub/src/com/veradroid/mini/MiniPanelActivity.java && ok "panel toggle, only on i.MX panels" || bad "panel toggle missing"
# KO3：用户确认过有效（#413），机型配置里默认开；别的机型不带。面板关的时候写 0（写 default 在 KO3 上关不掉）
grep -q '^EPD_IMX_WAITLOCK=1 ' host/models/ko3.conf && ok "KO3: on by default (model file)" || bad "ko3.conf default missing"
[ "$(grep -l '^EPD_IMX_WAITLOCK=' host/models/*.conf | wc -l | tr -d ' ')" = 1 ] && ok "no other model changes the default" || bad "other models set it: $(grep -l '^EPD_IMX_WAITLOCK=' host/models/*.conf | tr '\n' ' ')"
grep -q 'applySetting("EPD_IMX_WAITLOCK", wlOn\[0\] ? "1" : "0")' android/MiniStub/src/com/veradroid/mini/MiniPanelActivity.java && ok "panel writes an explicit 0 when turned off" || bad "panel writes default when off"
[ $fail = 0 ] && echo "imx_waitlock_test: PASS" || { echo "imx_waitlock_test: FAIL"; exit 1; }
