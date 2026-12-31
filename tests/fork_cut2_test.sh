#!/bin/sh
# 看门狗少起进程，第二批（走查 12-25 按函数的进程表，kv-5136）：充电闲置检查算过一次就先不再算；唤醒窗口还剩几秒放变量里；
# 保护常驻程序读 pid 不起 cat；vd_timeout 的写法只探测一次并导出。这里测行为没变、该省的调用确实省了。
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
bad() { echo "FAIL($l) $*"; fail=1; }
for l in ${FC2_LINES:-mini}; do
    B=${FC2_BASE:-host/boot}
    rm -rf $T/w1 $T/w2 $T/up $T/tmo.calls
    # 1 wake_quiet_rem_v / wake_in_grace / wake_quiet：结果和以前一样，而且不套子 shell（用“变量在调用后还在”来证明）
    out=$(W=$T/w1 WAKE_UPTIME=$T/up sh -c '
        mkdir -p "$W"; . '"$B"'/lib/memkeep.sh 2>/dev/null
        lowmem_ram() { return 0; }
        echo "200.00 1.0" > "$WAKE_UPTIME"; wake_in_grace && echo "a:in" || echo "a:out"          # 没有 wake.up：不在窗口里
        wake_mark; wake_quiet_rem_v; echo "b:$WQ_REM"; echo "b2:$(wake_quiet_rem)"; wake_in_grace && echo "b3:in"
        echo "206.00 1.0" > "$WAKE_UPTIME"; wake_quiet_rem_v; echo "c:$WQ_REM"
        lowmem_ram() { return 1; }; wake_quiet_rem_v; echo "d:$WQ_REM"; wake_in_grace || echo "d2:out"
        WAKE_QUIET_S=0; wake_quiet_rem_v; echo "e:$WQ_REM"
        WAKE_QUIET_S=20; echo "240.00 1.0" > "$WAKE_UPTIME"; wake_quiet_rem_v; echo "f:$WQ_REM"            # Mini 没有 wake_quiet（看门狗不为唤醒窗口推后）' 2>/dev/null)
    [ "$out" = 'a:out
b:10
b2:10
b3:in
c:4
d:0
d2:out
e:0
f:0' ] || bad "唤醒窗口的结果不对：$(echo "$out" | tr '\n' ' ')"
    awk '/^wake_in_grace\(\)/,/^}/; /^wake_quiet\(\)/,/^}/' $B/lib/memkeep.sh | grep -q '\$(wake_quiet_rem)' && bad "wake_in_grace / wake_quiet 还套着 \$(wake_quiet_rem)"
    # 2 sleep_charge_idle_tick：离闲置够久还早时，下一轮不再起 stat / date / lipc；到时间了照常触发
    out=$(W=$T/w2 X=$T/w2/kfb ICI_UPTIME=$T/up sh -c '
        mkdir -p "$X"; . '"$B"'/lib/sleep.sh 2>/dev/null
        t() { :; }; sleep_plog() { :; }; alive() { return 0; }; fis() { return 1; }; bat_charging() { return 0; }
        pidof() { return 1; }
        NOW=100000; date() { echo $NOW; }
        stat() { echo x >> "$W/stat.calls"; echo $LAST; }
        vd_timeout() { shift; case "$1" in lipc-get-prop) echo x >> "$W/lipc.calls"; echo 600 ;; lipc-set-prop) echo x >> "$W/pb.calls" ;; esac; }
        touch "$W/lastinput"; n() { if [ -f "$1" ]; then wc -l < "$1" | tr -d " "; else echo 0; fi; }
        echo "5000.00 1.0" > "$ICI_UPTIME"; LAST=$((NOW - 30)); sleep_charge_idle_tick             # 才闲了 30 秒：算一次，记下最早 300 秒后再看
        echo "1:lipc=$(n $W/lipc.calls) skip=$ICI_SKIP_UNTIL pb=$(n $W/pb.calls)"
        echo "5100.00 1.0" > "$ICI_UPTIME"; NOW=$((NOW + 100)); sleep_charge_idle_tick             # 100 秒后：还在跳过期，不起任何进程
        echo "2:lipc=$(n $W/lipc.calls)"
        echo "5301.00 1.0" > "$ICI_UPTIME"; NOW=$((NOW + 201)); LAST=$((NOW - 10)); sleep_charge_idle_tick   # 跳过期满：重新算（这期间点过屏，只闲了 10 秒）
        echo "3:lipc=$(n $W/lipc.calls) skip=$ICI_SKIP_UNTIL"
        echo "5601.00 1.0" > "$ICI_UPTIME"; NOW=$((NOW + 300)); LAST=$((NOW - 700)); sleep_charge_idle_tick   # 又过 300 秒，这次真的闲了 700 秒：触发
        echo "4:lipc=$(n $W/lipc.calls) pb=$(n $W/pb.calls) skip=[$ICI_SKIP_UNTIL]"' 2>/dev/null)
    [ "$out" = '1:lipc=1 skip=5300 pb=0
2:lipc=1
3:lipc=2 skip=5601
4:lipc=3 pb=1 skip=[]' ] || bad "充电闲置检查的跳过不对：$(echo "$out" | tr '\n' ' ')"
    # 3 host_oom_protect 不起 cat；start_helpers 里探测一次 vd_timeout 并导出
    awk '/^host_oom_protect\(\)/,/^}/' $B/lib/watchdog.sh | grep -q '\$(cat ' && bad "host_oom_protect 还在起 cat"
    awk '/^start_helpers\(\)/,/^}/' $B/veradroid.sh | grep -q 'vd_timeout 1 true' && awk '/^start_helpers\(\)/,/^}/' $B/veradroid.sh | grep -q 'export VD_TMO' || bad "start_helpers 没有先探测并导出 vd_timeout 的写法"
    out=$(sh -c '. '"$B"'/lib/common.sh >/dev/null 2>&1
        timeout() { echo x >> '"$T"'/tmo.calls; shift; "$@"; }; : > '"$T"'/tmo.calls
        vd_timeout 1 true; a=$(wc -l < '"$T"'/tmo.calls | tr -d " ")
        x=$(vd_timeout 1 echo hi); y=$(vd_timeout 1 echo hi); b=$(wc -l < '"$T"'/tmo.calls | tr -d " ")
        echo "$x $y $((b - a))"' 2>/dev/null)
    [ "$out" = "hi hi 2" ] || bad "探测过一次以后，子 shell 里的 vd_timeout 还在重新探测（两次调用应当只多 2 次 timeout）：$out"
done
[ $fail = 0 ] && echo "fork_cut2_test: PASS" || exit 1
