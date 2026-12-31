#!/bin/sh
# 横屏方向锁（#542 KO3 Mini / #310）：选了横屏，微信读书不能把画面转回竖屏
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
D=android/MiniStub; J=$D/src/com/veradroid/mini/RotLockService.java
[ -f $J ] || { echo "FAIL no RotLockService.java"; exit 1; }
grep -q 'android:name=".RotLockService"' $D/AndroidManifest.xml && ok "service registered" || bad "service not in the manifest"
grep -q 'SCREEN_ORIENTATION_NOSENSOR' $J && ok "asks for the screen's own orientation" || bad "no NOSENSOR"
grep -q 's.equals("90") || s.equals("270")' $J && ok "only when rotated 90 / 270" || bad "not limited to 90 / 270"
grep -q 'FLAG_NOT_TOUCHABLE' $J && grep -q 'lp.x = -8' $J && ok "takes no touches, sits off screen" || bad "window flags / position"
grep -q 'RotLockService.sync(this)' $D/src/com/veradroid/mini/KioskActivity.java && grep -q 'RotLockService.sync(this)' $D/src/com/veradroid/mini/MiniPanelActivity.java && ok "applied at start and when the panel opens" || bad "not applied"
[ $fail = 0 ] && echo "rotlock_test: PASS" || { echo "rotlock_test: FAIL"; exit 1; }
