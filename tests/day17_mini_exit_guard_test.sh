#!/bin/sh
# 回归测试（第十七棒支线 17C）：
# Mini 同步完整版 #529 退出返回 Kindle 超时保护加固：
#   1. framework.sh / stop.sh / return-kindle.sh 语法与关键超时/循环上限检查
#   2. fw_wait_ready 真实耗时封顶 + 未注册/老固件 frameworkStarted=1 降级提前放行
#   3. fw_cold_wait 在纯 POSIX vd_timeout (VD_TMO_STYLE=none) 下对卡死的 lipc 正常超时退出
#   4. kindle_home 超时短上限 (KH_FAIL_MAX) + pillow/appmgrd/xrefresh 超时保护
#   5. vdkaf_stop 对忽略 SIGTERM 的残留进程 SIGKILL 回收（防与 cvm 争抢 com.lab126.kaf）
#   6. fw_restore_running 总预算到达后剩余服务转后台，不阻塞退出链路
#   7. fw_chroot_dedupe 在 initctl 卡住/持续 start/ 时受时间上限保护
set -eu
cd "$(dirname "$0")/.."

PASS=0
FAIL=0
pass() { echo "  [PASS] $*"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $*" >&2; FAIL=$((FAIL + 1)); }

T=$(mktemp -d "${TMPDIR:-/tmp}/day17-mini-exit-guard.XXXXXX")
trap 'rm -rf "$T"' EXIT

mkstub() {
    mkdir -p "$1"
    cat > "$1/$2"
    chmod +x "$1/$2"
}

FW="host/boot/lib/framework.sh"
ST="host/boot/stop.sh"
CM="host/boot/lib/common.sh"
RK="host/boot/direct-boot/return-kindle.sh"

# ---- 1. 语法与静态防护检查 ----
syn_ok=1
for f in host/boot/*.sh host/boot/lib/*.sh host/boot/direct-boot/*.sh; do
    [ -f "$f" ] || continue
    if ! sh -n "$f" 2>/dev/null; then
        echo "    syntax error: $f" >&2
        syn_ok=0
    fi
done
if [ "$syn_ok" = 1 ] \
    && grep -Fq '_ri=0; while [ $_ri -lt 10 ] && grep -q " $R " /proc/mounts' "$ST" \
    && grep -Fq 'vd_timeout 5 sync' "$ST" \
    && grep -Fq '_fw_tmo 3 env DISPLAY=:0 xinput enable kindle-input-pt' "$FW" \
    && grep -Fq '_fw_tmo 3 env DISPLAY=:0 xrefresh' "$FW" \
    && grep -Fq 'killall -9 vdkaf vdkaf-sf' "$FW" \
    && grep -Fq '_rk_tmo 15 initctl start framework' "$RK" \
    && grep -Fq 'killall -9 vdkaf vdkaf-sf' "$RK"; then
    pass "all boot scripts pass sh -n & static #529 guards present (framework.sh, stop.sh, return-kindle.sh)"
else
    fail "syntax or static #529 guard check failed"
fi

# ---- 2. fw_wait_ready：真实耗时封顶 + 单次超时保护（含纯 POSIX vd_timeout none 兜底） ----
B2="$T/b2"
mkstub "$B2" lipc-get-prop <<'EOF'
#!/bin/sh
sleep 1
exit 1
EOF
mkstub "$B2" initctl <<'EOF'
#!/bin/sh
echo "framework_setup stop/waiting"
EOF
t0=$(date +%s)
rc=0
PATH="$B2:$PATH" sh -c '
    W="'"$T"'/w2"
    FWD="$W/fw"
    mkdir -p "$FWD"
    t() { echo "$*" >> "$W/log"; }
    VD_TMO_STYLE=none
    eval "$(awk "/^vd_timeout\(\)/,/^}/" "'"$CM"'")"
    . "'"$FW"'"
    FW_READY_MAX=2 FW_READY_FALLBACK_S=99 fw_wait_ready
    rc=$?
    [ "${FW_READY_OK:-9}" = 0 ] || { echo "expected FW_READY_OK=0, got ${FW_READY_OK:-unset}" >&2; exit 2; }
    exit $rc
' || rc=$?
el=$(( $(date +%s) - t0 ))
if [ "$rc" = 1 ] && [ "$el" -le 6 ]; then
    pass "fw_wait_ready bounded wall-clock timeout under POSIX vd_timeout (${el}s, rc=$rc)"
else
    fail "fw_wait_ready timeout test failed (rc=$rc, el=${el}s)"
fi

# ---- 3. fw_wait_ready：未注册/老固件 amazonRegistrationService 无应答时，frameworkStarted=1 触发降级提前放行 ----
B3="$T/b3"
mkstub "$B3" lipc-get-prop <<'EOF'
#!/bin/sh
if [ "$1" = "com.lab126.amazonRegistrationService" ]; then exit 1; fi
if [ "$1" = "com.lab126.kaf" ] && [ "$2" = "frameworkStarted" ]; then echo 1; exit 0; fi
exit 1
EOF
mkstub "$B3" lipc-probe <<'EOF'
#!/bin/sh
echo "go"
EOF
mkstub "$B3" initctl <<'EOF'
#!/bin/sh
echo "framework_setup stop/waiting"
EOF
t0=$(date +%s)
if PATH="$B3:$PATH" sh -c '
    W="'"$T"'/w3"
    FWD="$W/fw"
    mkdir -p "$FWD"
    t() { echo "$*" >> "$W/log"; }
    vd_timeout() { shift; "$@"; }
    . "'"$FW"'"
    FW_READY_MAX=20 FW_READY_FALLBACK_S=1 fw_wait_ready || exit 1
    [ "${FW_READY_OK:-0}" = 1 ] || exit 2
    grep -q "fallback: frameworkStarted=1" "$W/log" || exit 3
'; then
    el=$(( $(date +%s) - t0 ))
    if [ "$el" -le 4 ]; then
        pass "fw_wait_ready unregistered/legacy fallback (${el}s)"
    else
        fail "fw_wait_ready fallback took too long (${el}s)"
    fi
else
    fail "fw_wait_ready unregistered/legacy fallback failed"
fi

# ---- 4. fw_cold_wait：lipc 卡死时由纯 POSIX vd_timeout 打断，不无限挂死 ----
B4="$T/b4"
mkstub "$B4" lipc-get-prop <<'EOF'
#!/bin/sh
exec sleep 30
EOF
mkstub "$B4" initctl <<'EOF'
#!/bin/sh
echo "framework stop/waiting"
EOF
mkstub "$B4" pidof <<'EOF'
#!/bin/sh
exit 1
EOF
t0=$(date +%s)
rc=0
PATH="$B4:$PATH" sh -c '
    W="'"$T"'/w4"
    VD="'"$T"'/vd4"
    FWD="$W/fw"
    mkdir -p "$FWD" "$VD/logs"
    t() { echo "$*" >> "$W/log"; }
    VD_TMO_STYLE=none
    eval "$(awk "/^vd_timeout\(\)/,/^}/" "'"$CM"'")"
    . "'"$FW"'"
    FW_COLD_MAX=2 FW_COLD_RESTART=99 fw_cold_wait
    rc=$?
    [ "${FW_READY_OK:-9}" = 0 ] || { echo "expected FW_READY_OK=0, got ${FW_READY_OK:-unset}" >&2; exit 2; }
    exit $rc
' || rc=$?
el=$(( $(date +%s) - t0 ))
if [ "$rc" = 1 ] && [ "$el" -le 8 ]; then
    pass "fw_cold_wait breaks hanging lipc via POSIX vd_timeout (${el}s, rc=$rc)"
else
    fail "fw_cold_wait hanging lipc test failed (rc=$rc, el=${el}s)"
fi

# ---- 5. kindle_home：NOFW=1 且 FW_READY_OK=0 时走短上限 KH_FAIL_MAX，且对 pillow/appmgrd/xrefresh 加超时保护 ----
B5="$T/b5"
mkstub "$B5" lipc-probe <<'EOF'
#!/bin/sh
exit 1
EOF
mkstub "$B5" lipc-get-prop <<'EOF'
#!/bin/sh
exit 1
EOF
mkstub "$B5" lipc-set-prop <<'EOF'
#!/bin/sh
echo "set $*" >> "$TEST_CALLS"
exit 0
EOF
mkstub "$B5" xrefresh <<'EOF'
#!/bin/sh
echo "xrefresh" >> "$TEST_CALLS"
exit 0
EOF
t0=$(date +%s)
if TEST_CALLS="$T/kh_calls" PATH="$B5:$PATH" sh -c '
    W="'"$T"'/w5"
    FWD="$W/fw"
    mkdir -p "$FWD"
    t() { echo "$*" >> "$W/log"; }
    vd_timeout() { shift; "$@"; }
    . "'"$FW"'"
    NOFW=1 FW_READY_OK=0 KH_FAIL_MAX=1 kindle_home
    grep -q "com.lab126.appmgrd start" "$TEST_CALLS" || exit 1
    grep -q "disableEnablePillow enable" "$TEST_CALLS" || exit 2
    grep -q "xrefresh" "$TEST_CALLS" || exit 3
'; then
    el=$(( $(date +%s) - t0 ))
    if [ "$el" -le 5 ]; then
        pass "kindle_home short-cap after timeout + pillow/appmgrd/xrefresh (${el}s)"
    else
        fail "kindle_home short-cap took too long (${el}s)"
    fi
else
    fail "kindle_home short-cap test failed"
fi

# ---- 6. vdkaf_stop：忽略 SIGTERM 的残留进程必须被 kill -9 回收，防止占着 com.lab126.kaf ----
B6="$T/b6"
mkstub "$B6" usleep <<'EOF'
#!/bin/sh
sleep 0.05 2>/dev/null || true
EOF
if PATH="$B6:$PATH" sh -c '
    W="'"$T"'/w6"
    mkdir -p "$W"
    t() { :; }
    . "'"$FW"'"
    sh -c "trap \"\" TERM; sleep 30" &
    vp=$!
    echo "$vp" > "$W/vdkaf.pid"
    sleep 0.1 2>/dev/null || sleep 1
    vdkaf_stop
    sleep 0.1 2>/dev/null || sleep 1
    if kill -0 "$vp" 2>/dev/null; then
        kill -9 "$vp" 2>/dev/null || true
        exit 1
    fi
'; then
    pass "vdkaf_stop SIGKILL fallback clears stubborn vdkaf process"
else
    fail "vdkaf_stop did not SIGKILL stubborn vdkaf"
fi

# ---- 7. fw_restore_running：总预算到达后剩余服务转后台，不阻塞退出链路 ----
B7="$T/b7"
mkstub "$B7" start <<'EOF'
#!/bin/sh
sleep 1
echo "$1" >> "$TEST_STARTED"
exit 0
EOF
if TEST_STARTED="$T/rr_started" PATH="$B7:$PATH" sh -c '
    W="'"$T"'/w7"
    FWD="$W/fw"
    mkdir -p "$FWD"
    printf "svc1\nsvc2\nsvc3\n" > "$FWD/running0"
    t() { echo "$*" >> "$W/log"; }
    vd_timeout() { shift; "$@"; }
    . "'"$FW"'"
    fw_running() { :; }
    FW_RESTORE_MAX=1 fw_restore_running
    grep -q "restore budget (1s) reached" "$W/log" || exit 1
'; then
    pass "fw_restore_running budget guard offloads remaining services to background"
else
    fail "fw_restore_running budget guard failed"
fi

# ---- 8. fw_chroot_dedupe：initctl 一直返回 start/ 时受 5s 上限保护，不长时间阻塞 ----
B8="$T/b8"
mkstub "$B8" initctl <<'EOF'
#!/bin/sh
echo "chroot start/running"
EOF
mkstub "$B8" usleep <<'EOF'
#!/bin/sh
sleep 0.2 2>/dev/null || sleep 1
EOF
t0=$(date +%s)
if PATH="$B8:$PATH" sh -c '
    W="'"$T"'/w8"
    mkdir -p "$W"
    t() { :; }
    vd_timeout() { shift; "$@"; }
    . "'"$FW"'"
    fw_chroot_dedupe
'; then
    el=$(( $(date +%s) - t0 ))
    if [ "$el" -le 7 ]; then
        pass "fw_chroot_dedupe bounded wait (${el}s)"
    else
        fail "fw_chroot_dedupe took too long (${el}s)"
    fi
else
    fail "fw_chroot_dedupe failed"
fi

echo "=== day17_mini_exit_guard_test: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
