# SPDX-License-Identifier: GPL-3.0-or-later
# VeraDroid Mini 阅读空闲自动冻结（IDLE_FREEZE，默认 25 秒；0 = 关）：
# 纯阅读期间没人碰屏幕且画面超过 IDLE_FREEZE 秒无刷新时，用 cgroup freezer 暂冻 Android 容器并暂停 slirp4netns，
# 消除微信读书 / ART / binder / SurfaceFlinger 后台唤醒；下一次手指落下瞬间，C 层 veradroid-input 在转发触摸前
# 以亚毫秒级写 THAWED 解冻并触发 CPU 瞬时拉频（--idle-mark / --idle-freezer / --slirp-pid），零感知翻页。
# 安全护栏：仅在 cgroup freezer 内核、开机完成、veradroid-input 存活、无音频/无蓝牙翻页器/无 dex2oat/无 OTA/无网络下载时触发。
idle_vinput_args() {
    echo "--touch-stamp $X/lasttouch --idle-mark $W/idlefz --idle-freezer $FZ/freezer.state --slirp-pid $W/slirp.pid"
}
idle_net_bytes() {
    _inb_p=; read -r _inb_p < $W/pid 2>/dev/null || { echo 0; return 0; }
    _inb_s=0
    [ -r "/proc/$_inb_p/net/dev" ] || { echo 0; return 0; }
    while IFS= read -r _inb_l; do
        case "$_inb_l" in
            *:*)
                _inb_if=${_inb_l%%:*}
                case "$_inb_if" in *lo) continue ;; esac
                set -- ${_inb_l#*:}
                case "$1$9" in ''|*[!0-9]*) continue ;; esac
                _inb_s=$((_inb_s + $1 + $9)) ;;
        esac
    done < "/proc/$_inb_p/net/dev"
    echo "$_inb_s"
}
idle_mtime() { stat -c %Y "$1" 2>/dev/null || echo 0; }
idle_wd_hold() {
    [ -d $FZ/wd ] && return 0
    ss=$(sed 's#^#/proc/#; s#$#/comm#' $FZ/cgroup.procs 2>/dev/null | xargs grep -lx system_server 2>/dev/null | head -n 1)
    ss=${ss#/proc/}; ss=${ss%/comm}
    [ -n "$ss" ] || return 0
    wt=$(grep -lx watchdog /proc/$ss/task/*/comm 2>/dev/null | head -n 1)
    wt=${wt%/comm}; wt=${wt##*/}
    [ -n "$wt" ] || return 0
    mkdir $FZ/wd 2>/dev/null || return 0
    { echo FROZEN > $FZ/wd/freezer.state && echo $wt > $FZ/wd/tasks; } 2>/dev/null || { rmdir $FZ/wd 2>/dev/null; return 0; }
}
idle_freeze() {
    type vinput_reset >/dev/null 2>&1 && vinput_reset idle
    idle_wd_hold
    touch $W/idlefz
    date +%s > $W/idlefz.t
    echo FROZEN > $FZ/freezer.state 2>/dev/null
    if_i=0
    while [ -f $W/idlefz ] && [ "$(freezer_state)" != FROZEN ] && [ $if_i -lt 20 ]; do
        usleep 100000; if_i=$((if_i + 1))
    done
    if [ ! -f $W/idlefz ]; then
        echo THAWED > $FZ/freezer.state 2>/dev/null
        net_resume
        return 0
    fi
    if [ "$(freezer_state)" != FROZEN ]; then
        rm -f $W/idlefz
        echo THAWED > $FZ/freezer.state 2>/dev/null
        net_resume
        return 1
    fi
    net_pause
    type wifi_ps_set >/dev/null 2>&1 && wifi_ps_set on 2>/dev/null && rm -f $W/wifi.ps $W/wifi.quiet || true   # 标记一起清：否则解冻后摸屏 / 看门狗以为“已经关着”，省电一直开着（WIFI_PS=auto/off 都失效）
    _in_c=0; read -r _in_c < $W/idle.n 2>/dev/null || true
    case "$_in_c" in ''|*[!0-9]*) _in_c=0 ;; esac
    echo $((_in_c + 1)) > $W/idle.n
}
idle_unfreeze() {
    rm -f $W/idlefz
    echo THAWED > $FZ/freezer.state 2>/dev/null
    net_resume
}
idle_tick() {
    [ -f $X/ctl/sleep ] && { rm -f $W/idlefz; return 0; }
    n=${IDLE_FREEZE:-0}; case "$n" in ''|*[!0-9]*) n=0 ;; esac
    [ "$n" -gt 0 ] || [ -f $W/idlefz ] || [ -d $FZ/wd ] || return 0
    now=$(date +%s)
    b=$(idle_net_bytes)
    pb=; [ -r $W/idle.net ] && read -r pb < $W/idle.net 2>/dev/null || true
    echo "$b" > $W/idle.net
    if [ -f $W/idlefz ]; then
        _ifs=$(freezer_state)
        if [ "$_ifs" != FROZEN ]; then
            if [ "$_ifs" != THAWED ]; then
                idle_unfreeze; echo $now > $W/idle.woke
            else
                rm -f $W/idlefz
            fi
            return 0
        fi
        wk=${IDLE_WAKE:-120}; case "$wk" in ''|*[!0-9]*) wk=120 ;; esac
        _ift=0; [ -r $W/idlefz.t ] && read -r _ift < $W/idlefz.t 2>/dev/null || true
        if [ "$n" = 0 ] || ! alive $W/input.pid || [ -f $W/fwd.id ] || [ -f $W/adbfwd.id ] || [ -f /tmp/mini-ota.lock ] || [ -f $W/mini-update.lock ] || pidof dex2oat >/dev/null 2>&1 || { [ -f $W/dl.active ] && [ $((now - $(idle_mtime $W/dl.active))) -lt 35 ]; } || { alive $W/bt.pid && { [ -s $W/bt.state ] || { type bt_input_present >/dev/null 2>&1 && bt_input_present; }; }; } || [ $((now - ${_ift:-0})) -ge "$wk" ]; then
            idle_unfreeze; echo $now > $W/idle.woke
        fi
        return 0
    fi
    if [ -d $FZ/wd ] && [ "$(freezer_state)" = THAWED ]; then
        tw=$(idle_mtime $X/lasttouch)
        wo=0; [ -r $W/idle.woke ] && read -r wo < $W/idle.woke 2>/dev/null || true
        [ "${wo:-0}" -gt "$tw" ] && tw=$wo
        [ $((now - tw)) -ge 4 ] && wd_release
    fi
    [ "$n" -gt 0 ] || return 0
    [ -f $W/booted ] || return 0
    fz_signal && return 0
    [ "$(freezer_state)" = THAWED ] || return 0
    alive $W/input.pid || return 0
    [ -f $W/fwd.id ] && return 0
    [ -f $W/adbfwd.id ] && return 0
    [ -f /tmp/mini-ota.lock ] && return 0
    [ -f $W/mini-update.lock ] && return 0
    pidof dex2oat >/dev/null 2>&1 && return 0
    [ -f $W/dl.active ] && [ $((now - $(idle_mtime $W/dl.active))) -lt 35 ] && return 0
    # SINGLE_APP_AUDIO=1 merely keeps audioserver alive so WeRead won't deadlock; only block idle freeze when audio is actually active.
    [ "${VD_AUDIO:-0}" = 0 ] && [ ! -f "$W/audio.active" ] && [ ! -f "$W/bt.audio" ] || return 0
    for _as_f in /proc/asound/card*/pcm*/sub*/status; do
        [ -r "$_as_f" ] || continue
        read -r _as_l < "$_as_f" 2>/dev/null || continue
        [ "$_as_l" = "state: RUNNING" ] && return 0
    done
    if pidof vdbtkeys >/dev/null 2>&1 && { [ -s $W/bt.state ] || { type bt_input_present >/dev/null 2>&1 && bt_input_present; }; }; then return 0; fi
    fg=; [ -r $X/fg ] && read -r fg < $X/fg 2>/dev/null || true
    case ",${IDLE_FREEZE_EXCLUDE:-}," in *",$fg,"*) [ -n "$fg" ] && return 0 ;; esac
    [ -n "$b" ] && [ -n "$pb" ] && [ $((b - pb)) -lt 4096 ] || return 0
    lt=$(idle_mtime $X/lasttouch)
    [ $((now - lt)) -ge "$n" ] || return 0
    le=$(idle_mtime $W/epd.log)
    wo=0; [ -r $W/idle.woke ] && read -r wo < $W/idle.woke 2>/dev/null || true
    if [ $((now - le)) -lt "$n" ]; then
        [ "${wo:-0}" -gt "$lt" ] && [ $((now - ${wo:-0})) -ge 15 ] || return 0
    fi
    idle_freeze
}
