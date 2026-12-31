#!/bin/sh
# S26（#471 / #474 KT6 彻底退出后异常掉电）：
#  1. stop.sh：即使 compile.pss 不在，非 SSH 调试保活时也会兜底检查并把 preventScreenSaver 写回 0；
#  2. common.sh userstore_check stop：检查并记录 preventScreenSaver、/sys/power/wake_lock、volumd 状态、cpufreq 调速器进 last-stop.log；
#     发现 preventScreenSaver!=0 / volumd=T / cpufreq=performance 自动修复并写日志；SSH keep-awake 存在时不误关 preventScreenSaver。
# 用法：sh tests/exit_power_test.sh   全过返回 0
set -eu
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  [PASS] $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  [FAIL] $1" >&2; }

S=$REPO_DIR/host/boot/stop.sh
C=$REPO_DIR/host/boot/lib/common.sh

# 静态检查
sh -n "$S" && sh -n "$C" && ok "sh -n stop.sh & common.sh" || bad "sh -n failed"
grep -q 'cleared stale powerd preventScreenSaver=' "$S" \
    && grep -q 'lipc-get-prop com.lab126.powerd preventScreenSaver' "$S" \
    && ok "stop.sh falls back to clearing preventScreenSaver even without compile.pss" \
    || bad "stop.sh missing fallback preventScreenSaver cleanup"

# 实跑 userstore_check stop（全部外部依赖换成临时桩，无设备本机可跑）
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

run_uc() {
    rm -rf "$T/run"
    mkdir -p "$T/run/bin" "$T/run/vd" "$T/run/sys" "$T/run/proc/4242" "$T/run/cpu/cpu0/cpufreq"
    echo "123.45 67.89" > "$T/run/proc/uptime"
    : > "$T/run/proc/mounts"
    echo "${1:-0}" > "$T/run/pss"
    echo "${2:-S}" > "$T/run/vstate"
    printf 'Name:\tvolumd\nState:\t%s (sleeping)\n' "${2:-S}" > "$T/run/proc/4242/status"
    printf '%s\n' "${3:-}" > "$T/run/wake_lock"
    printf '%s\n' "${4:-ondemand}" > "$T/run/cpu/cpu0/cpufreq/scaling_governor"
    printf '%s\n' "${5:-interactive ondemand performance}" > "$T/run/cpu/cpu0/cpufreq/scaling_available_governors"
    [ "${6:-0}" = 1 ] && touch "$T/run/ssh.keep"
    echo "${7:-0}" > "$T/run/fail_set"

    cat > "$T/run/bin/lipc-get-prop" <<'EOF'
#!/bin/sh
cat "$RT/pss" 2>/dev/null
EOF
    cat > "$T/run/bin/lipc-set-prop" <<'EOF'
#!/bin/sh
[ "$(cat "$RT/fail_set" 2>/dev/null)" = 1 ] && exit 1
val=
for a; do val=$a; done
echo "$val" > "$RT/pss"
exit 0
EOF
    cat > "$T/run/bin/pidof" <<'EOF'
#!/bin/sh
[ "$1" = volumd ] && echo 4242
exit 0
EOF
    cat > "$T/run/bin/kill" <<'EOF'
#!/bin/sh
if [ "$1" = -CONT ] && [ "$2" = 4242 ]; then
    printf 'Name:\tvolumd\nState:\tS (sleeping)\n' > "$RT/proc/4242/status"
    echo CONT >> "$RT/kill.log"
    exit 0
fi
exit 0
EOF
    chmod +x "$T/run/bin/lipc-get-prop" "$T/run/bin/lipc-set-prop" "$T/run/bin/pidof" "$T/run/bin/kill"

    RT=$T/run VD=$T/run/vd SYS=$T/run/sys \
    UC_PROC=$T/run/proc UC_WAKE_LOCK=$T/run/wake_lock \
    UC_CPUFREQ_DIR=$T/run/cpu UC_SSH_KEEPAWAKE=$T/run/ssh.keep \
    PATH="$T/run/bin:$PATH" sh -c '
        t() { echo "$*" >> "$VD/t.log"; }
        vd_timeout() { shift; "$@"; }
        img_loops() { :; }
        _vd_uniq() { eval "$1=u1"; }
        kill() {
            if [ "$1" = -CONT ] && [ "$2" = 4242 ]; then
                printf "Name:\tvolumd\nState:\tS (sleeping)\n" > "$RT/proc/4242/status"
                echo CONT >> "$RT/kill.log"
                return 0
            fi
            command kill "$@"
        }
        eval "$(awk "/^userstore_check\\(\\)/{p=1} p{print} p && /^}$/{exit}" "'"$C"'")"
        userstore_check stop
    ' 2>/dev/null
}

# 场景 A：一切正常
run_uc 0 S "" ondemand "ondemand performance" 0 0 && rc=0 || rc=$?
log=$(cat "$T/run/vd/last-stop.log" 2>/dev/null)
[ "$rc" = 0 ] && case "$log" in *"after stop: clean"*"| pwr: pss=0 wake_lock=none volumd=S gov=ondemand"*) ok "case A clean: pwr summary logged to last-stop.log" ;; *) bad "case A log: $log" ;; esac

# 场景 B：preventScreenSaver=1 + volumd=T + wake_lock=powerd_busy + cpufreq=performance (可用 interactive / conservative)
run_uc 1 T "powerd_busy  usb_wake" performance "conservative interactive performance" 0 0 && rc=0 || rc=$?
log=$(cat "$T/run/vd/last-stop.log" 2>/dev/null)
pss_after=$(cat "$T/run/pss")
gov_after=$(cat "$T/run/cpu/cpu0/cpufreq/scaling_governor")
if [ "$rc" = 0 ] && [ "$pss_after" = 0 ] && [ "$gov_after" = interactive ] \
   && grep -q '^CONT$' "$T/run/kill.log" 2>/dev/null; then
    case "$log" in
        *"repaired:"*"volumd(4242)=was-stopped"*"preventScreenSaver=1->0"*"cpufreq(cpu0)=performance->interactive"*"wake_lock=powerd_busy usb_wake"*"volumd=S"*"gov=interactive"*)
            ok "case B anomalies auto-repaired (pss->0, volumd CONT, cpufreq->interactive) and logged" ;;
        *) bad "case B log mismatch: $log" ;;
    esac
else
    bad "case B repair failed: rc=$rc pss=$pss_after gov=$gov_after log=$log"
fi

# 场景 C：SSH keep-awake 存在时不误清 preventScreenSaver
run_uc 1 S "" ondemand "ondemand performance" 1 0 && rc=0 || rc=$?
log=$(cat "$T/run/vd/last-stop.log" 2>/dev/null)
pss_after=$(cat "$T/run/pss")
[ "$rc" = 0 ] && [ "$pss_after" = 1 ] && case "$log" in *"pss=1(ssh)"*) ok "case C ssh keep-awake preserved" ;; *) bad "case C log: $log" ;; esac

# 场景 D：preventScreenSaver 写回失败时标为异常并返回非 0
run_uc 1 S "" ondemand "ondemand performance" 0 1 && rc=0 || rc=$?
log=$(cat "$T/run/vd/last-stop.log" 2>/dev/null)
[ "$rc" != 0 ] && case "$log" in *"USER STORE / USB NOT CLEAN:"*"preventScreenSaver=1"*) ok "case D failed pss reset flagged as NOT CLEAN" ;; *) bad "case D log: $log" ;; esac

echo "=== exit_power_test: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
