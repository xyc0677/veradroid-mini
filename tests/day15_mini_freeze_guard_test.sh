#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Regression test for #539 / #540 (KPW3 5.16.2.1.1 + Mini 0.4.104 reading freeze / hard-lock guard):
#   1. All host/boot/*.sh and host/boot/lib/*.sh pass sh -n (BusyBox 1.28 compatible)
#   2. vd_timeout fallback (VD_TMO_STYLE=none) prevents epd.fifo / ctl/cmd write deadlock
#   3. helpers_supervise sliding-window restart + host_oom_protect + idlefz unfreeze
#   4. idle_tick FREEZING guard + android_thaw ss_release + wd_thaw_guard (FROZEN / stale ctl/sleep)
#   5. wake_boost / wake_in_grace / mem_fg_protect (vdfg) / reading_active_s background yield

REPO=$(cd "$(dirname "$0")/.." && pwd)
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s\n' "$1"; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/day15-freeze-guard.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

# ---------------------------------------------------------------------------
# 1. All host/boot/*.sh and host/boot/lib/*.sh pass sh -n
# ---------------------------------------------------------------------------
_syn_fail=0
for _f in "$REPO"/host/boot/*.sh "$REPO"/host/boot/lib/*.sh; do
    sh -n "$_f" 2>/dev/null || { _syn_fail=1; printf '  syntax error: %s\n' "$_f"; }
done
if [ "$_syn_fail" -eq 0 ]; then
    ok "all host/boot/*.sh and host/boot/lib/*.sh pass sh -n"
else
    bad "syntax check failed"
fi

# ---------------------------------------------------------------------------
# 2. vd_timeout fallback (VD_TMO_STYLE=none) prevents FIFO write deadlock
# ---------------------------------------------------------------------------
run_t2() {
    . "$REPO/host/boot/lib/common.sh"
    . "$REPO/host/boot/lib/webadmin.sh"
    W="$TMP/t2/w"; X="$W/kfb"; SYS="$TMP/t2/sys"; VD="$TMP/t2/vd"
    mkdir -p "$W" "$X/ctl" "$SYS" "$VD"
    mkfifo "$X/epd.fifo" "$X/ctl/cmd"
    alive() { return 0; }
    VD_TMO_STYLE=none
    # Direct vd_timeout 1s against readerless FIFO must return 124 (not hang)
    vd_timeout 1 sh -c 'echo TEST > "$1"' sh "$X/epd.fifo" >/dev/null 2>&1
    rc_tmo=$?
    # wa_trusted with readerless ctl/cmd must also time out via vd_timeout (capped at 1s for fast test)
    CMD_TOK="tok123"
    _orig_vd_timeout() {
        vt_s=$1; shift
        [ "$vt_s" -gt 1 ] && vt_s=1
        VD_TMO_STYLE=none
        "$@" &
        vt_p=$!; vt_k=0; vt_lim=$((vt_s * 10)); vt_to=0
        while kill -0 "$vt_p" 2>/dev/null; do
            if [ "$vt_k" -ge "$vt_lim" ]; then
                kill "$vt_p" 2>/dev/null
                usleep 200000 2>/dev/null || sleep 1
                kill -9 "$vt_p" 2>/dev/null
                vt_to=1; break
            fi
            if usleep 100000 2>/dev/null; then vt_k=$((vt_k + 1)); else sleep 1; vt_k=$((vt_k + 10)); fi
        done
        wait "$vt_p" 2>/dev/null; vt_rc=$?
        [ "$vt_to" = 1 ] && return 124
        return "$vt_rc"
    }
    vd_timeout() { _orig_vd_timeout "$@"; }
    wa_trusted "storage info" >/dev/null 2>&1
    rc_wa=$?
    echo "rc_tmo=$rc_tmo|rc_wa=$rc_wa"
}
_r2=$(run_t2)
if [ "$_r2" = "rc_tmo=124|rc_wa=124" ]; then
    ok "vd_timeout none-fallback breaks readerless epd.fifo & ctl/cmd deadlock ($_r2)"
else
    bad "vd_timeout fallback unexpected ($_r2)"
fi

# ---------------------------------------------------------------------------
# 3. helpers_supervise sliding window + host_oom_protect + idlefz unfreeze
# ---------------------------------------------------------------------------
run_t3() {
    . "$REPO/host/boot/lib/watchdog.sh"
    W="$TMP/t3/w"; X="$W/kfb"; SYS="$TMP/t3/sys"; VD="$TMP/t3/vd"; FZ="$W/freezer/vd"; FWD="$W/fw"
    mkdir -p "$W" "$X/ctl" "$SYS" "$VD/bin" "$FZ" "$FWD"
    printf '#!/bin/sh\nexit 0\n' > "$VD/bin/veradroid-epd"
    chmod +x "$VD/bin/veradroid-epd"
    WD_UPTIME="$TMP/t3/uptime"
    echo "100.00 0.00" > "$WD_UPTIME"
    t() { :; }
    alive() { return 1; }
    epd_send() { echo "epd_send:$*" >> "$TMP/t3/ops"; }
    display_start() { echo "display_start" >> "$TMP/t3/ops"; echo 99999 > "$W/epd.pid"; }
    input_touch_start() { echo "input_touch_start" >> "$TMP/t3/ops"; echo 99998 > "$W/input.pid"; return 0; }
    idle_unfreeze() { echo "idle_unfreeze" >> "$TMP/t3/ops"; rm -f "$W/idlefz"; }
    host_oom_protect() { echo "host_oom_protect" >> "$TMP/t3/ops"; }

    # Sliding window: 3 restarts within 600s allowed, 4th blocked, then +601s allowed again
    a1=0; a2=0; a3=0; a4=0; a5=0
    wd_restart_allow "$W/test.ts" 3 600 && a1=1
    echo "200.00 0.00" > "$WD_UPTIME"
    wd_restart_allow "$W/test.ts" 3 600 && a2=1
    echo "300.00 0.00" > "$WD_UPTIME"
    wd_restart_allow "$W/test.ts" 3 600 && a3=1
    echo "400.00 0.00" > "$WD_UPTIME"
    wd_restart_allow "$W/test.ts" 3 600 && a4=1
    echo "705.00 0.00" > "$WD_UPTIME"
    wd_restart_allow "$W/test.ts" 3 600 && a5=1

    # helpers_supervise restarts dead epd & input, unfreezes idlefz, and calls host_oom_protect
    echo 11111 > "$W/epd.pid"
    echo 22222 > "$W/input.pid"
    : > "$W/idlefz"
    KFB_TOUCH=""; KFB_KEYS_VIRT=""
    helpers_supervise
    oom_cnt=$(grep -c '^host_oom_protect$' "$TMP/t3/ops" 2>/dev/null || echo 0)
    ufz_cnt=$(grep -c '^idle_unfreeze$' "$TMP/t3/ops" 2>/dev/null || echo 0)
    dsp_cnt=$(grep -c '^display_start$' "$TMP/t3/ops" 2>/dev/null || echo 0)
    inp_cnt=$(grep -c '^input_touch_start$' "$TMP/t3/ops" 2>/dev/null || echo 0)
    echo "win=$a1$a2$a3$a4$a5|oom=$oom_cnt|ufz=$ufz_cnt|dsp=$dsp_cnt|inp=$inp_cnt"
}
_r3=$(run_t3)
if [ "$_r3" = "win=11101|oom=2|ufz=1|dsp=1|inp=1" ]; then
    ok "helpers_supervise sliding window, idlefz unfreeze & host_oom_protect ($_r3)"
else
    bad "helpers_supervise behavior unexpected ($_r3)"
fi

# ---------------------------------------------------------------------------
# 4. idle_tick FREEZING guard + android_thaw ss_release + wd_thaw_guard
# ---------------------------------------------------------------------------
run_t4() {
    . "$REPO/host/boot/lib/freeze.sh"
    . "$REPO/host/boot/lib/idle.sh"
    . "$REPO/host/boot/lib/watchdog.sh"
    W="$TMP/t4/w"; X="$W/kfb"; SYS="$TMP/t4/sys"; VD="$TMP/t4/vd"; FZ="$W/freezer/vd"
    mkdir -p "$W" "$X/ctl" "$SYS" "$VD" "$FZ/ss"
    echo cgroup > "$W/fzmode"
    echo FREEZING > "$FZ/freezer.state"
    echo FROZEN > "$FZ/ss/freezer.state"
    printf '4242\n' > "$FZ/ss/tasks"
    : > "$FZ/tasks"
    t() { :; }
    alive() { return 0; }
    vinput_reset() { :; }
    cpu_gov_restore() { :; }
    net_resume() { echo "net_resume" >> "$TMP/t4/ops"; }
    epd_send() { echo "epd_send:$*" >> "$TMP/t4/ops"; }
    freezer_setup() { return 0; }
    wd_hold() { :; }
    wd_release_later() { :; }

    # Case 4a: idle_tick sees idlefz + FREEZING -> must thaw & net_resume (not just rm idlefz)
    : > "$W/idlefz"
    idle_tick
    s4a_fz=$(cat "$FZ/freezer.state")
    s4a_mk=0; [ -f "$W/idlefz" ] && s4a_mk=1
    s4a_nr=$(grep -c '^net_resume$' "$TMP/t4/ops" 2>/dev/null || echo 0)

    # Case 4b: wd_thaw_guard sees FROZEN + leftover $FZ/ss + stale ctl/sleep while active
    echo FROZEN > "$FZ/freezer.state"
    mkdir -p "$FZ/ss"
    echo FROZEN > "$FZ/ss/freezer.state"
    printf '5151\n' > "$FZ/ss/tasks"
    echo active > "$W/sleep.cur"
    : > "$X/ctl/sleep"
    wd_thaw_guard
    s4b_fz=$(cat "$FZ/freezer.state")
    s4b_ss=$(cat "$FZ/ss/freezer.state" 2>/dev/null || echo REMOVED)
    s4b_sl=0; [ -f "$X/ctl/sleep" ] && s4b_sl=1
    s4b_mv=$(grep -c '^5151$' "$FZ/tasks" 2>/dev/null || echo 0)
    s4b_fl=$(grep -c '^epd_send:FULL$' "$TMP/t4/ops" 2>/dev/null || echo 0)

    # Case 4c: wd_thaw_guard must NOT clear ctl/sleep during splash.on
    : > "$W/splash.on"
    : > "$X/ctl/sleep"
    wd_thaw_guard
    s4c_sl=0; [ -f "$X/ctl/sleep" ] && s4c_sl=1
    echo "4a=$s4a_fz,$s4a_mk,$s4a_nr|4b=$s4b_fz,$s4b_ss,$s4b_sl,$s4b_mv,$s4b_fl|4c=$s4c_sl"
}
_r4=$(run_t4)
if [ "$_r4" = "4a=THAWED,0,1|4b=THAWED,THAWED,0,1,1|4c=1" ]; then
    ok "idle_tick FREEZING guard, ss_release & wd_thaw_guard ($_r4)"
else
    bad "freeze/thaw guard unexpected ($_r4)"
fi

# ---------------------------------------------------------------------------
# 5. wake_boost / wake_in_grace / mem_fg_protect (vdfg) / reading_active_s yield
# ---------------------------------------------------------------------------
run_t5() {
    . "$REPO/host/boot/lib/memkeep.sh"
    . "$REPO/host/boot/lib/compile.sh"
    . "$REPO/host/boot/lib/mini-update.sh"
    . "$REPO/host/boot/lib/appslim.sh"
    . "$REPO/host/boot/lib/network.sh"
    W="$TMP/t5/w"; X="$W/kfb"; SYS="$TMP/t5/sys"; VD="$TMP/t5/vd"
    CG="$TMP/t5/cg"
    CPU="$TMP/t5/cpufreq"
    mkdir -p "$W" "$X/ctl" "$SYS/data/system" "$VD" "$CG/vdkeep" "$CPU"
    echo 60 > "$CG/memory.swappiness"
    : > "$CG/cgroup.procs"
    echo 0 > "$CG/vdkeep/memory.swappiness"
    printf '8001\n' > "$CG/vdkeep/cgroup.procs"
    echo 396000 > "$CPU/scaling_min_freq"
    echo 996000 > "$CPU/scaling_max_freq"
    WAKE_UPTIME="$TMP/t5/uptime"
    WAKE_CPUFREQ_DIR="$CPU"
    MEMKEEP_CG="$CG/vdkeep"
    MEMFG_CG="$CG/vdfg"
    echo "500.00 0.00" > "$WAKE_UPTIME"
    t() { :; }
    alive() { _p=$(cat "$1" 2>/dev/null); [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null; }
    lowmem_ram() { return 0; }
    bg_pkg_pids() {
        if [ "$1" = com.tencent.weread.eink ]; then echo "8001 8002"
        elif [ "$1" = com.duokan.reader ]; then echo "9001"
        fi
    }

    # 5a. wake_boost raises min_freq to max_freq, wake_in_grace=1 for 10s, heal restores min_freq
    WAKE_BOOST_MS=2000
    wake_boost
    wb_hi=$(cat "$CPU/scaling_min_freq")
    wg_in=0; wake_in_grace && wg_in=1
    echo "511.00 0.00" > "$WAKE_UPTIME"
    wg_out=0; wake_in_grace && wg_out=1
    wake_boost_heal force
    wb_lo=$(cat "$CPU/scaling_min_freq")

    # 5b. mem_fg_protect puts 8002 in vdfg (keeps 8001 in vdkeep), moves back on home
    mem_fg_protect com.tencent.weread.eink
    fg_swp=$(cat "$MEMFG_CG/memory.swappiness" 2>/dev/null)
    fg_has2=$(grep -cx 8002 "$MEMFG_CG/cgroup.procs" 2>/dev/null || true)
    fg_has1=$(grep -cx 8001 "$MEMFG_CG/cgroup.procs" 2>/dev/null || true)
    mem_fg_protect home
    fg_mark=0; [ -f "$W/memfg.vdfg" ] && fg_mark=1
    rt_has2=$(grep -cx 8002 "$CG/cgroup.procs" 2>/dev/null || true)

    # 5c. compile_idle_s honors $X/lasttouch even without $W/lastinput, and reading_active_s yields
    echo "100" > "$W/booted"
    echo "com.tencent.weread.eink 10050 0 /data/user/0/com.tencent.weread.eink" > "$SYS/data/system/packages.list"
    touch "$X/lasttouch"
    cis=$(compile_idle_s)
    cis_ok=0; [ "$cis" -lt 10 ] 2>/dev/null && cis_ok=1
    ra_ok=0; reading_active_s 30 && ra_ok=1

    # weread_aot_autosync_tick must defer while reading_active_s 30 is true
    weread_aot_autosync_tick
    aot_def=0; [ ! -f "$W/weread.aot.sync.started" ] && aot_def=1

    # net_watch_tick periodic must defer while reading_active_s 15 is true, but change still triggers
    NET_UPTIME="$WAKE_UPTIME"
    NET_CHECK_S=60
    net_sig() { echo "$TEST_NET_SIG"; }
    net_sig_cheap() { return 1; }   # 别读测试机自己的 /proc/net（Linux 上会判成“没变化”）
    net_heal_kick() { echo "kick:$1" >> "$TMP/t5/netops"; }
    TEST_NET_SIG="wlan0-a"
    echo "wlan0-a" > "$W/net.sig"
    echo "100 ok" > "$W/net.last"
    net_watch_tick
    nk_per=$(grep -c '^kick:periodic$' "$TMP/t5/netops" 2>/dev/null || true)
    [ -n "$nk_per" ] || nk_per=0
    TEST_NET_SIG="wlan0-b"
    net_watch_tick
    nk_chg=$(grep -c '^kick:change$' "$TMP/t5/netops" 2>/dev/null || true)
    [ -n "$nk_chg" ] || nk_chg=0

    echo "wb=$wb_hi,$wb_lo|wg=$wg_in,$wg_out|fg=$fg_swp,$fg_has2,$fg_has1,$fg_mark,$rt_has2|rd=$cis_ok,$ra_ok,$aot_def|net=$nk_per,$nk_chg"
}
_r5=$(run_t5)
if [ "$_r5" = "wb=996000,396000|wg=1,0|fg=10,1,0,0,1|rd=1,1,1|net=0,1" ]; then
    ok "wake_boost, wake_in_grace, vdfg & reading-active yield ($_r5)"
else
    bad "wake_boost / vdfg / yield unexpected ($_r5)"
fi

echo "=== day15_mini_freeze_guard_test: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
