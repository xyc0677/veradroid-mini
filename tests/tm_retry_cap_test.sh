#!/bin/sh
# 打开应用耗时的统计（watchdog.sh tm_app_check）：dumpsys 出不来时最多再试 2 次就放弃这几条。以前没有上限，老机型上每一轮都重跑
# 一次最长 10 秒的 dumpsys、一直跑下去（走查 12-25：kv-5136 上 10 分钟 29 次；老机型真机 #624 的 timing.log 里一条 open 都没有）。
cd "$(dirname "$0")/.." || exit 2
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
fail=0
for L in ${TM_TEST_DIRS:-host/boot}; do
    out=$(
        W="$T/w"; X="$W/kfb"; SYS="$T/sys"; rm -rf "$W" "$SYS"; mkdir -p "$W" "$X" "$SYS"; touch "$W/booted"
        : > "$T/calls"; : > "$T/log"; : > "$T/put"
        . "$L/lib/watchdog.sh"
        t() { echo "$*" >> "$T/log"; }
        tm_now() { TM_NOW=1050000; }
        tm_put() { echo "$1 $2 $3" >> "$T/put"; }
        pidof() { return 0; }
        MODE=dead
        adb_sh_t() { echo x >> "$T/calls"
            [ "$MODE" = dead ] && return 124
            [ "$MODE" = ok4 ] && { printf '1050.00 6.60 0 0\n  Hist #0: ActivityRecord{aaa u0 com.tencent.weread.eink/.MainActivity t1}\n    lastVisibleTime=-1s200ms nowVisible=true\n1050.20 6.61 0 0\n'; return 0; }
            printf '1050.00 0.00\n  Hist #0: ActivityRecord{aaa u0 com.tencent.weread.eink/.MainActivity t1}\n    lastVisibleTime=-1s200ms nowVisible=true\n1050.20 0.00\n'; }
        n() { wc -l < "$T/calls" | tr -d ' '; }
        # 1 一条待算的打开，dumpsys 一直不回：第 1 次 + 再试 2 次 = 3 次后放弃，之后各轮不再跑
        echo "1040000 com.tencent.weread.eink open" > "$W/tm.pend"
        for i in 1 2 3 4 5 6; do tm_app_check; done
        echo "A calls=$(n) pend=$([ -s "$W/tm.pend" ] && echo y || echo n) work=$([ -e "$W/tm.work" ] && echo y || echo n) drops=$(grep -c 'dropping the pending open timings' "$T/log")"
        # 2 放弃以后来了新的一条：重新从头数（又是 3 次）
        : > "$T/calls"; echo "1041000 com.tencent.weread.eink open" > "$W/tm.pend"
        for i in 1 2 3 4 5; do tm_app_check; done
        echo "B calls=$(n) pend=$([ -s "$W/tm.pend" ] && echo y || echo n)"
        # 3 失败两次后成功：照常记一条，计数清零
        : > "$T/calls"; : > "$T/put"; echo "1041500 com.tencent.weread.eink open" > "$W/tm.pend"
        tm_app_check; tm_app_check; MODE=ok; tm_app_check
        echo "C calls=$(n) put=$(wc -l < "$T/put" | tr -d ' ') fails=${TM_FAILS:-unset} pend=$([ -s "$W/tm.pend" ] && echo y || echo n)"
        # 3b 老内核（3.0.35）的 /proc/uptime 一行有 4 个数：也要认得出来、照常记一条（以前只认 2 个数，老机型上永远算不出来）
        MODE=ok4; : > "$T/calls"; : > "$T/put"; echo "1041600 com.tencent.weread.eink open" > "$W/tm.pend"
        tm_app_check
        echo "C4 calls=$(n) put=$(wc -l < "$T/put" | tr -d ' ') pend=$([ -s "$W/tm.pend" ] && echo y || echo n)"
        # 4 成功之后又连着失败：仍然是 3 次才放弃（没有把前面的失败次数带过来）
        MODE=dead; : > "$T/calls"; echo "1041800 com.tencent.weread.eink open" > "$W/tm.pend"
        for i in 1 2 3 4; do tm_app_check; done
        echo "D calls=$(n) pend=$([ -s "$W/tm.pend" ] && echo y || echo n)"
    ) 2>/dev/null
    want='A calls=3 pend=n work=n drops=1
B calls=3 pend=n
C calls=3 put=1 fails=0 pend=n
C4 calls=1 put=1 pend=n
D calls=3 pend=n'
    [ "$out" = "$want" ] || { echo "FAIL ($L): $(echo "$out" | tr '\n' ';')"; fail=1; }
done
[ $fail = 0 ] && echo "tm_retry_cap_test: PASS" || exit 1
