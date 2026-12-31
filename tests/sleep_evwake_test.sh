#!/bin/sh
# 屏保中的出屏保事件守候（host/boot/lib/sleep.sh sleep_poll_saver / sleep_saver_evw_*；完整版 perf/resume 3b65a033 / 8f5e8a2b 移植，
# 用例照完整版 tests/sleep-wake-poll-test.sh 的 1 / 1b / 1c）。真的 sleep.sh + 假 lipc 工具，要 perl（超时和亚秒计时）：
#  1  没有任何事件、powerd state 变 active：轮询照样在两三秒内醒来（守候不影响原来的轮询兜底）
#  1b 慢轮询阶段（间隔 6 秒）、state 还停在 screenSaver：outOfScreenSaver 一到 1.5 秒内醒来；单独的 wakeupFromSuspend 不算醒来；
#     醒来记下 sleep.evwake.t（核对宽限）；离开屏保后守候进程收掉
#  1c 核对宽限：事件醒来 180 秒内 state 还说 screenSaver 不拉回屏保，isScreenSaver=1 或过了宽限照常拉回
#  1d 新的一次屏保先清掉上一次晚写的 sleep.evwake；SLEEP_SAVER_EV=0 不起守候
# 用法：sh tests/sleep_evwake_test.sh   全过返回 0
cd "$(dirname "$0")/.." || exit 2
S=host/boot/lib/sleep.sh
fail=0; bad() { echo "FAIL $1"; fail=1; }
command -v perl >/dev/null 2>&1 || { echo "sleep_evwake_test: skipped (no perl)"; exit 0; }
T=$(mktemp -d "${TMPDIR:-/tmp}/vd-evwake.XXXXXX") || exit 2
mkdir -p "$T/bin"
trap ': > "$T/stop"; kill $(cat "$T/watch.pid" 2>/dev/null) 2>/dev/null; sleep 0.5; [ -n "$KEEP" ] && echo "$T" || rm -rf "$T"' EXIT

# ---- 假工具 ----
cat > "$T/bin/lipc-get-prop" <<EOF
#!/bin/sh
case "\$*" in
    *isScreenSaver*) [ -s "$T/ss.val" ] && { cat "$T/ss.val"; exit 0; }; exit 1 ;;
esac
cat "$T/powerd.state" 2>/dev/null
EOF
cat > "$T/bin/lipc-wait-event" <<EOF
#!/bin/sh
# 单次：从 $T/events 取第一行（取走），在订阅列表（\$2）里就打印退出，不在就丢掉（像漏掉的事件）；\$T/stop 在就退出（测试收尾）
echo "\$2" >> "$T/subs"
while [ ! -f "$T/stop" ]; do
    if [ -s "$T/events" ]; then
        ev=\$(sed -n 1p "$T/events"); sed 1d "$T/events" > "$T/events.n.\$\$"; mv "$T/events.n.\$\$" "$T/events"
        case ",\$2," in *",\$ev,"*) echo "\$ev"; exit 0 ;; esac
    fi
    sleep 0.2
done
exit 1
EOF
cat > "$T/bin/usleep" <<'EOF'
#!/bin/sh
perl -e 'select(undef,undef,undef,$ARGV[0]/1000000)' "${1:-0}"
EOF
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
now() { perl -MTime::HiRes=time -e 'printf "%.2f\n", time'; }
vd_timeout() { vt_s=$1; shift; perl -e 'alarm shift; exec @ARGV' "$vt_s" "$@"; }

run_watch() {
    W=$T/w; X=$T/x; VD=$T/vd; SYS=$T/sys; LOG=$T/log; rm -rf "$W" "$X" "$T/applied" "$T/stop" "$T/subs"; mkdir -p "$W" "$X/ctl" "$VD" "$SYS"
    export W X VD SYS LOG
    echo screenSaver > "$T/powerd.state"; : > "$T/events"; : > "$T/applied"
    t() { echo "$(now) $*" >> "$T/log"; }
    sleep_plog() { echo "$(now) plog $*" >> "$T/log"; }
    freezer_state() { echo THAWED; }
    kindle_ui_mode() { echo stop; }
    . "$S"
    sleep_plog() { echo "$(now) plog $*" >> "$T/log"; }
    sleep_apply() { echo "$(now) $1" >> "$T/applied"; echo "$1" > "$W/sleep.cur"; case "$1" in saver) : > "$W/saver_frozen" ;; active) rm -f "$W/saver_frozen" ;; esac; }
    ( sleep_watch ) </dev/null >/dev/null 2>&1 &
    echo $! > "$W/sleep.pid"; cp "$W/sleep.pid" "$T/watch.pid"
}
applied_at() { awk -v w="$1" '$2 == w { print $1; exit }' "$T/applied"; }
wait_applied() { i=0; while [ $i -lt $(( $2 * 5 )) ]; do [ -n "$(applied_at "$1")" ] && return 0; usleep 200000; i=$((i + 1)); done; return 1; }
stop_watch() { { rm -f "$W/sleep.pid"; : > "$T/stop"; kill $(cat "$T/watch.pid"); wait; sleep 0.5; } 2>/dev/null; }

# ---- 1. 没有事件，只靠轮询 ----
run_watch
wait_applied saver 8 || bad "(1) powerd already in the saver at start, saver not applied"
usleep 1500000
t0=$(now); echo active > "$T/powerd.state"
if wait_applied active 10; then
    d=$(perl -e "printf '%.1f', $(applied_at active) - $t0")
    perl -e "exit($d <= 2.8 ? 0 : 1)" || bad "(1) wake without events handled after ${d}s (want <= 2.8)"
else bad "(1) wake without events never handled"; fi
stop_watch

# ---- 1b. 事件唤醒 ----
SLEEP_POLL_FAST_N=0; SLEEP_POLL_SAVER_S=6; export SLEEP_POLL_FAST_N SLEEP_POLL_SAVER_S
run_watch
wait_applied saver 8 || bad "(1b) saver not applied"
usleep 2500000
grep -qx 'outOfScreenSaver,exitingScreenSaver,goingToPasswdDlg' "$T/subs" 2>/dev/null || bad "(1b) no event watcher subscribed to outOfScreenSaver,exitingScreenSaver,goingToPasswdDlg in the saver"
echo wakeupFromSuspend >> "$T/events"; usleep 1500000
[ -z "$(applied_at active)" ] || bad "(1b) wakeupFromSuspend alone woke Android (periodic wakeups would thaw it)"
t0=$(now); echo outOfScreenSaver >> "$T/events"
if wait_applied active 10; then
    d=$(perl -e "printf '%.1f', $(applied_at active) - $t0")
    # 打断轮询那一轮 sleep 要看 /proc/<pid>/comm（防 pid 复用）：没有 /proc 的机器（macOS）只能等那一轮睡完，不比时间
    if [ -r /proc/self/comm ]; then
        perl -e "exit($d <= 1.5 ? 0 : 1)" || bad "(1b) outOfScreenSaver handled after ${d}s (want <= 1.5; poll interval 6 s)"
    else echo "(1b: no /proc here, ${d}s; the <= 1.5 s check needs Linux)"; fi
else bad "(1b) outOfScreenSaver event never handled"; fi
[ -s "$W/sleep.evwake.t" ] || bad "(1b) event wake did not record sleep.evwake.t (reconcile grace)"
usleep 500000
[ ! -f "$W/sleep.evw.pid" ] || bad "(1b) event watcher pid file left after leaving the saver"
[ ! -f "$W/sleep.evwake" ] || bad "(1b) sleep.evwake left after the wake was handled"
stop_watch
unset SLEEP_POLL_FAST_N SLEEP_POLL_SAVER_S

# ---- 1c. 核对宽限 ----
(
    W=$T/w1c; X=$T/x1c; VD=$T/vd1c; SYS=$T/sys1c; LOG=$T/log1c
    rm -rf "$W" "$X"; mkdir -p "$W" "$X/ctl" "$VD" "$SYS"; export W X VD SYS LOG
    t() { :; }; sleep_plog() { :; }; freezer_state() { echo THAWED; }; kindle_ui_mode() { echo stop; }
    . "$S"
    sleep_apply() { echo "$1" >> "$T/1c.applied"; echo "$1" > "$W/sleep.cur"; }
    sleep() { :; }; usleep() { :; }
    for st in screenSaver readyToSuspend; do
        sleep_raw_state() { echo $st; }
        rm -f "$T/1c.applied"; echo active > "$W/sleep.cur"; sw_now; echo "$sw_n" > "$W/sleep.evwake.t"
        echo 0 > "$T/ss.val"; sleep_reconcile
        [ ! -s "$T/1c.applied" ] || echo "FAIL (1c $st) reconcile re-entered the saver right after an event wake (isScreenSaver=0)" >> "$T/1c.fail"
        echo 1 > "$T/ss.val"; sleep_reconcile
        grep -qx saver "$T/1c.applied" 2>/dev/null || echo "FAIL (1c $st) reconcile ignored isScreenSaver=1 during the grace period" >> "$T/1c.fail"
        rm -f "$T/1c.applied"; echo active > "$W/sleep.cur"; echo 0 > "$T/ss.val"; echo $((sw_n - 400)) > "$W/sleep.evwake.t"; sleep_reconcile
        grep -qx saver "$T/1c.applied" 2>/dev/null || echo "FAIL (1c $st) reconcile still ignoring the saver state after the grace period" >> "$T/1c.fail"
        [ ! -f "$W/sleep.evwake.t" ] || echo "FAIL (1c $st) expired sleep.evwake.t not removed" >> "$T/1c.fail"
    done
    rm -f "$T/1c.applied" "$T/ss.val"
)
[ -f "$T/1c.fail" ] && { cat "$T/1c.fail"; fail=1; }

# ---- 1d. 旧 evwake 不算；SLEEP_SAVER_EV=0 ----
(
    W=$T/w1d; X=$T/x1d; rm -rf "$W" "$X" "$T/subs"; mkdir -p "$W" "$X/ctl"; export W X
    t() { :; }; sleep_plog() { :; }; freezer_state() { echo THAWED; }; kindle_ui_mode() { echo stop; }
    . "$S"
    sleep_apply() { echo "$1" >> "$T/1d.applied"; echo "$1" > "$W/sleep.cur"; rm -f "$W/sleep.pid"; }
    sleep_raw_state() { echo screenSaver; }
    n=0; sleep() { n=$((n + 1)); [ $n -ge 3 ] && rm -f "$W/sleep.pid"; return 0; }
    SLEEP_SAVER_EV=0
    me=$$; echo $$ > "$W/sleep.pid"; echo saver > "$W/sleep.cur"; : > "$W/saver_frozen"
    echo outOfScreenSaver > "$W/sleep.evwake"      # 上一次屏保的守候被杀前晚写的
    sleep_poll_saver
    [ ! -s "$T/1d.applied" ] || echo "FAIL (1d) a stale sleep.evwake from the previous saver woke Android" >> "$T/1d.fail"
    [ ! -f "$W/sleep.evw.pid" ] || echo "FAIL (1d) SLEEP_SAVER_EV=0 still started the event watcher" >> "$T/1d.fail"
    [ ! -s "$T/subs" ] || echo "FAIL (1d) SLEEP_SAVER_EV=0 still subscribed" >> "$T/1d.fail"
    # sleep_watch_stop 收拾守候留下的文件
    command sleep 30 & sp=$!; echo $sp > "$W/sleep.pid"
    for f in sleep.evw.pid sleep.evw.out sleep.evwake sleep.evwake.t sleep.nap; do echo 1 > "$W/$f"; done
    sleep_watch_stop
    for f in sleep.evw.pid sleep.evw.out sleep.evwake sleep.evwake.t sleep.nap; do [ ! -f "$W/$f" ] || echo "FAIL (1d) sleep_watch_stop left $f" >> "$T/1d.fail"; done
    kill $sp 2>/dev/null
)
[ -f "$T/1d.fail" ] && { cat "$T/1d.fail"; fail=1; }

[ $fail = 0 ] && echo "sleep_evwake_test: ok"
exit $fail
