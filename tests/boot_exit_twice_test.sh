#!/bin/sh
# 开机画面还在时，手势回 Kindle 要 20 秒内做两次；开机完成后还是一次
cd "$(dirname "$0")/.." || exit 1
fail=0; is() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: [$2] != [$3]"; fail=1; fi; }
T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT; W=$T; X=$T/kfb; AL=$T/al; mkdir -p "$X/ctl"
sed -n '/^boot_exit_ok()/,/^}/p' host/boot/action.sh | sed "s#/proc/uptime#$T/up#" > "$T/f.sh"; . "$T/f.sh"
r() { if boot_exit_ok; then echo go; else echo wait; fi; }
echo "100.5 1" > "$T/up"; is "没有开机画面：直接回" "$(r)" go
: > "$T/splash.on"; is "开机中第一次：不退" "$(r)" wait
echo "115.0 1" > "$T/up"; is "20 秒内第二次：退" "$(r)" go
is "确认后清掉记号" "$([ -f "$T/exit.ask" ] && echo y || echo n)" n
r >/dev/null; echo "140.0 1" > "$T/up"; is "隔了 25 秒：算新的第一次" "$(r)" wait
echo "150.0 1" > "$T/up"; is "再做一次：退" "$(r)" go
echo "160.0 1" > "$T/up"; r > /dev/null; echo "5.0 1" > "$T/up"; is "时间倒退（重启过）：算第一次" "$(r)" wait
: > "$T/up"; is "读不到时间：不拦（一定要能退）" "$(r)" go
echo "170.0 1" > "$T/up"; : > "$T/booted"; is "开机完成后：一次就退" "$(r)" go
is "只有手势走这一关" "$(grep -c 'kindle|return) boot_exit_ok || return 0' host/boot/action.sh)" 1
is "开机画面提示再做一次" "$(grep -c '要回 Kindle：请再长按一次同一个角' host/boot/lib/splash.sh)" 1
is "长期日志写明是手势" "$(grep -c 'exit: asked by a gesture' host/boot/action.sh)" 1
exit $fail
