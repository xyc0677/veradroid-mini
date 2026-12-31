#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Cleanly exit VeraDroid Mini and return to stock Kindle OS when Direct-Boot is active.
# 1. Stops Mini cleanly (stop.sh --shutdown) to unmount loop image, swapfile, and stop vdkaf.
# 2. Arms one-shot boot-kindle-once (safety fallback if reboot is needed).
# 3. Attempts fast live handoff via initctl start framework + kppmainapp;
#    if live start succeeds, clears boot-kindle-once so next cold boot still Direct-Boots.
#    If live start fails, keeps boot-kindle-once and falls back to reboot.
{
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH

VD=${VD:-/mnt/base-us/veradroid-mini}
STATE="$VD/state"
W=/dev/shm/veradroid-mini
RLOG=/tmp/veradroid-mini-return-kindle.log

exec >>"$RLOG" 2>&1
echo "== $(date '+%F %T' 2>/dev/null || echo now) return-kindle.sh begin =="

# #529：纯 POSIX 单次超时兜底（兼容无 timeout 的老 BusyBox）
_rk_tmo() {
    _rt_s=$1; shift
    if timeout 1 true 2>/dev/null; then timeout "$_rt_s" "$@"
    elif timeout -t 1 true 2>/dev/null; then timeout -t "$_rt_s" "$@"
    else
        case "$_rt_s" in ''|0|*[!0-9]*) "$@"; return $? ;; esac
        "$@" &
        _rt_p=$!; _rt_k=0; _rt_lim=$((_rt_s * 10)); _rt_to=0
        while kill -0 "$_rt_p" 2>/dev/null; do
            if [ "$_rt_k" -ge "$_rt_lim" ]; then
                kill "$_rt_p" 2>/dev/null
                usleep 200000 2>/dev/null || sleep 1
                kill -9 "$_rt_p" 2>/dev/null
                _rt_to=1; break
            fi
            if usleep 100000 2>/dev/null; then _rt_k=$((_rt_k + 1)); else sleep 1; _rt_k=$((_rt_k + 10)); fi
        done
        wait "$_rt_p" 2>/dev/null; _rt_rc=$?
        [ "$_rt_to" = 1 ] && return 124
        return "$_rt_rc"
    fi
}
_rk_now_s() {
    _rn_u=
    [ -r /proc/uptime ] && read -r _rn_u _ < /proc/uptime 2>/dev/null || true
    _rn_u=${_rn_u%%.*}
    case "$_rn_u" in ''|*[!0-9]*) date +%s 2>/dev/null || echo 0 ;; *) echo "$_rn_u" ;; esac
}

mkdir -p "$STATE" 2>/dev/null || true
# Arm one-shot stock Kindle boot before stopping anything (safe if power drops or reboot fallback runs)
: > "$STATE/boot-kindle-once" 2>/dev/null || true
rm -f "$W/direct-boot.active" 2>/dev/null || true
_rk_tmo 5 sync 2>/dev/null || true

# Stop Mini cleanly (also stops vdkaf, frees swapfile, loop device, and /mnt/base-us)
if [ -f "$VD/boot/stop.sh" ]; then
    VD_STOP_REASON="return-kindle" sh "$VD/boot/stop.sh" --shutdown || true
fi

# Ensure vdkaf is gone so Amazon framework can claim com.lab126.kaf
killall vdkaf vdkaf-sf 2>/dev/null || true
if pidof vdkaf vdkaf-sf >/dev/null 2>&1; then
    usleep 300000 2>/dev/null || sleep 1
    killall -9 vdkaf vdkaf-sf 2>/dev/null || true
fi

# Clear upstart restart counters so starting framework/kppmainapp never triggers respawn reboot
for svc in framework kppmainapp; do
    rm -f "/var/run/upstart/$svc.restarts" "/var/local/upstart/$svc.restarts" 2>/dev/null || true
done

# Attempt live handoff to stock Kindle OS
LIVE_OK=0
if command -v initctl >/dev/null 2>&1 && [ -f /etc/upstart/framework.conf ]; then
    echo "starting stock Kindle framework via initctl..."
    _rk_tmo 15 initctl start framework >/dev/null 2>&1 || true
    _rk_t0=$(_rk_now_s); i=0
    while [ "$i" -lt 15 ] && [ $(( $(_rk_now_s) - _rk_t0 )) -lt 15 ]; do
        if _rk_tmo 3 initctl status framework 2>/dev/null | grep -q 'start/' || pidof cvm >/dev/null 2>&1; then
            LIVE_OK=1
            break
        fi
        sleep 1
        i=$((i + 1))
    done

    if [ "$LIVE_OK" = 1 ] && [ -f /etc/upstart/kppmainapp.conf ]; then
        if ! _rk_tmo 3 initctl status kppmainapp 2>/dev/null | grep -q 'start/'; then
            echo "starting stock Kindle kppmainapp via initctl..."
            _rk_tmo 15 initctl start kppmainapp >/dev/null 2>&1 || true
        fi
    fi
fi

if [ "$LIVE_OK" = 1 ]; then
    # Live handoff succeeded; clear one-shot override so next power-on still Direct-Boots
    rm -f "$STATE/boot-kindle-once" 2>/dev/null || true
    _rk_tmo 5 sync 2>/dev/null || true
    echo "return-kindle: live handoff to stock Kindle succeeded"
    exit 0
fi

# Fallback: boot-kindle-once remains armed so reboot boots cleanly into stock Kindle OS
echo "return-kindle: live handoff unavailable, rebooting into stock Kindle (boot-kindle-once armed)"
_rk_tmo 5 sync 2>/dev/null || true
reboot >/dev/null 2>&1 || /sbin/reboot >/dev/null 2>&1 || true
exit 0
}
