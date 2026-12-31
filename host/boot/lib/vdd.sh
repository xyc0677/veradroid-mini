# SPDX-License-Identifier: GPL-3.0-or-later
# Phase 2 Rust Unified Host Daemon (vdd).
# Default ON (VDD_RUST=1) when $VD/bin/vdd is present; set VDD_RUST=0 in
# mini-config.conf or $SYS/settings.conf for instant rollback to shell loops.

# 读小文件不起进程（看门狗一轮里七成的外部命令是 $(cat 小文件)，走查 12-25）。每个用到的文件自己带一份定义：有的库会被单独引用。
# fis <文件> <值>：文件第一行等于这个值（代替 [ "$(cat f 2>/dev/null)" = v ]）；rd <变量> <文件>：第一行读进变量，读不了时变量为空并返回 1。
fis() { _fi=; [ -r "$1" ] && { read -r _fi < "$1"; } 2>/dev/null; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] || return 1; { read -r "$1" < "$2"; } 2>/dev/null; return 0; }
vdd_enabled() {
    [ "${VDD_RUST:-1}" = 1 ] || return 1
    [ -x "$VD/bin/vdd" ]
}

vdd_start() {
    vdd_enabled || return 0
    rd _vdp "$W/vdd.pid"
    if [ -n "$_vdp" ] && kill -0 "$_vdp" 2>/dev/null; then
        return 0
    fi
    [ -p "$X/ctl/vdd.cmd" ] || { rm -f "$X/ctl/vdd.cmd"; mkfifo "$X/ctl/vdd.cmd" 2>/dev/null && chmod 666 "$X/ctl/vdd.cmd" 2>/dev/null; }
    ( cd / && exec "$VD/bin/vdd" \
        --work-dir "$W" \
        --kfb-dir "$X" \
        --vd-dir "$VD" \
        --sys-dir "$SYS" \
        --single-app "${SINGLE_APP:-com.tencent.weread.eink}" \
        --cmd-fifo "$X/ctl/vdd.cmd" \
        --epd-fifo "$X/epd.fifo" \
        --fallback-fifo "$X/ctl/cmd" \
        --watchdog-sec 10 \
        --idle-freeze-sec "${IDLE_FREEZE:-0}" ) </dev/null >>"$W/vdd.log" 2>&1 &
    echo $! > "$W/vdd.pid"
    type t >/dev/null 2>&1 && t "vdd: started Rust unified host daemon (pid $(cat "$W/vdd.pid" 2>/dev/null))"
    return 0
}

vdd_stop() {
    rd _vdp "$W/vdd.pid"
    if [ -n "$_vdp" ] && kill -0 "$_vdp" 2>/dev/null; then
        kill -TERM "$_vdp" 2>/dev/null
        _vi=0; while kill -0 "$_vdp" 2>/dev/null && [ $_vi -lt 10 ]; do usleep 100000; _vi=$((_vi + 1)); done
        kill -9 "$_vdp" 2>/dev/null
    fi
    rm -f "$W/vdd.pid" "$W/vdd.status" "$W/vdd.heartbeat" "$X/ctl/vdd.cmd" 2>/dev/null
    return 0
}
