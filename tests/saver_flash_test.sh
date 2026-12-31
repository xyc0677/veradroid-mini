#!/bin/sh
# 屏保图（不透明）要用整屏闪刷画：fbink 的两条画法都得带 -c -f，否则休眠前那一屏会透在图上（#616）。
# 透明息屏那一支是故意叠在书页上的：不清屏、不闪刷。
cd "$(dirname "$0")/.." || exit 1
f=host/boot/lib/sleep.sh
fail=0
body=$(awk '/^saver_draw\(\) \{/ { p = 1 } p { print } p && /^}/ { exit }' "$f")
[ -n "$body" ] || { echo "FAIL: 找不到 saver_draw"; exit 1; }
# 不透明分支：else 之后到 fi 之前
opaque=$(printf '%s\n' "$body" | awk '/^        else$/ { p = 1; next } p && /^        fi$/ { exit } p { print }')
n_all=$(printf '%s\n' "$opaque" | grep -c '"\$FBINK" -q ')
n_cf=$(printf '%s\n' "$opaque" | grep -c '"\$FBINK" -q -c -f ')
[ "$n_all" = 2 ] && [ "$n_cf" = 2 ] || { echo "FAIL: 不透明屏保图的 fbink 画法应有 2 条且都带 -c -f（现在 $n_cf / $n_all）"; fail=1; }
trans=$(printf '%s\n' "$body" | awk '/sv_trans" = 1 \] && \[ "\$sv_alpha" = 1 \]/ { p = 1; next } p && /^        else$/ { exit } p { print }')
printf '%s\n' "$trans" | grep '"\$FBINK"' | grep -q -e ' -c ' -e ' -f ' && { echo "FAIL: 透明息屏那一支不该清屏或闪刷"; fail=1; }
sh -n "$f" || { echo "FAIL: $f 语法错误"; fail=1; }
[ "$fail" = 0 ] && echo "saver_flash_test: PASS"
exit $fail
