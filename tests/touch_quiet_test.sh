#!/bin/sh
# 看门狗让路（memkeep.sh touch_quiet；翻页卡顿 12-25）：醒来时用户刚点过屏幕就等到离那次点按满 2 秒再干活，
# 没点过 / 点过很久了不等，TOUCH_QUIET_S=0 关掉，最多一共等 6 秒；三条线的看门狗循环都接上了。
cd "$(dirname "$0")/.." || exit 1
fail=0
for l in mini; do
    T=$(mktemp -d); mkdir -p "$T/w" "$T/x"
    run() { # 环境... -> 打印 sleep 被叫的参数序列
        env "$@" TW="$T/w" TX="$T/x" sh -c '
            t() { :; }
            . "$1" 2>/dev/null
            W=$TW; X=$TX
            sleep() { echo "sleep $1"; : > "$W/slept"; }
            touch_quiet; echo "rc=$?"' sh "host/boot/lib/memkeep.sh" 2>/dev/null | tr '\n' ' '
    }
    # 没有时间文件：不等
    o=$(run A=1); [ "$o" = "rc=0 " ] || { echo "FAIL($l) 没有点按记录却等了：$o"; fail=1; }
    # 刚点过：等（1 或 2 秒）。假的 sleep 不真的睡，所以会连着判断，最多 3 轮
    : > "$T/w/lastinput"
    o=$(run A=1); case "$o" in "sleep 2 sleep 2 sleep 2 rc=0 "|"sleep 2 sleep 2 sleep 1 rc=0 "|"sleep 2 sleep 1 sleep 1 rc=0 "|"sleep 1 sleep 1 sleep 1 rc=0 ") ;; *) echo "FAIL($l) 刚点过没有等或等了超过 3 轮：$o"; fail=1 ;; esac
    # 关掉
    o=$(run TOUCH_QUIET_S=0); [ "$o" = "rc=0 " ] || { echo "FAIL($l) TOUCH_QUIET_S=0 还在等：$o"; fail=1; }
    # 很久以前点的：不等
    touch -t 202001010000 "$T/w/lastinput"
    o=$(run A=1); [ "$o" = "rc=0 " ] || { echo "FAIL($l) 很久以前的点按也等了：$o"; fail=1; }
    # 另一个时间文件（lasttouch）是新的：也认
    : > "$T/x/lasttouch"
    o=$(run A=1); case "$o" in "sleep "*) ;; *) echo "FAIL($l) 不认 lasttouch：$o"; fail=1 ;; esac
    grep -q 'type touch_quiet >/dev/null 2>&1 && touch_quiet' "host/boot/lib/watchdog.sh" || { echo "FAIL($l): 看门狗循环没有调用 touch_quiet"; fail=1; }
    rm -rf "$T"
done
[ "$fail" = 0 ] && echo "touch-quiet-test: PASS"
exit $fail
