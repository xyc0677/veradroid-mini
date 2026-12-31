#!/bin/sh
# “正在恢复 Kindle 界面”上的提示：只在有“回 Kindle 更快”这个选项、现在没开、也没被自动退回过的机器上显示
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
T=$(mktemp -d); mkdir -p $T/sys
sed -n '/^fw_fast_hint_ok() {/,/^}/p' host/boot/lib/framework.sh > $T/f.sh
q() { printf "MemTotal: %s kB\n" "$2" > $T/meminfo; SYS=$T/sys KINDLE_UI=$1 FAST_HINT=${3:-1} VD_MEMINFO=$T/meminfo sh -c ". $T/f.sh; fw_fast_hint_ok && echo y || echo n"; }
[ "$(q auto 502000)" = y ] && ok "512 MB, default way: hint shown" || bad "512 MB default: $(q auto 502000)"
[ "$(q freeze 502000)" = n ] && ok "already on: no hint" || bad "freeze shows the hint"
[ "$(q keep 502000)" = n ] && ok "keep: no hint" || bad "keep shows the hint"
[ "$(q auto 250000)" = n ] && ok "256 MB (no such option in the panel): no hint" || bad "256 MB shows the hint"
[ "$(q auto 502000 0)" = n ] && ok "FAST_HINT=0: no hint" || bad "FAST_HINT=0 ignored"
: > $T/sys/kui-fast.bad
[ "$(q auto 502000)" = n ] && ok "auto-reverted once (kui-fast.bad): no hint" || bad "bad mark ignored"
rm -rf $T
grep -q 'if fw_fast_hint_ok; then' host/boot/lib/framework.sh && grep -q '回 Kindle：更快' host/boot/lib/framework.sh && ok "wait screen uses the hint, names the panel button" || bad "not wired"
grep -q '"回 Kindle：省内存（默认）"' android/MiniStub/src/com/veradroid/mini/MiniPanelActivity.java && ok "panel button text matches the hint" || bad "panel label changed: update the hint"
[ $fail = 0 ] && echo "fast_hint_test: PASS" || { echo "fast_hint_test: FAIL"; exit 1; }
