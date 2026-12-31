#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# 开机直接进 Android（direct-boot）的逃生口（#527：KT2 更新后停在 Kindle 开机画面，强制重启几次都出不来）。
# 原有保护只在“开机没成功”时计数；Android 起来了但屏幕没画出来时，60 秒后计数就清零，怎么重启都逃不出去。
# 这里加两道不看“成没成功”的保护，由 veradroid.sh 在 VD_DIRECT_BOOT=1 时最早调用（随 OTA 更新，
# 不用重装 /etc/upstart 里的任务）：
#   1. db_escape_check：10 分钟内连续第 3 次开机 → 返回 0，调用方关掉 direct-boot、恢复 Kindle 界面。
#   2. db_escape_watch：开机 DB_WATCH_SECS 秒后 Android 还没起来（既没有 $W/direct-boot.ok 也没有 $W/booted）→ 同样处理。
#      Android 起来了就不动它（首次编译等会很久）；那种情况靠第 1 条逃生。
# 只用 POSIX sh + BusyBox 1.28 能跑的写法；路径可用环境变量覆盖（测试用）。
DB_STATE=${DB_STATE:-/mnt/base-us/veradroid-mini/state}
DB_LOGS=${DB_LOGS:-/mnt/base-us/veradroid-mini/logs}
DB_W=${DB_W:-/dev/shm/veradroid-mini}
DB_QUICK_SECS=${DB_QUICK_SECS:-600}
DB_QUICK_MAX=${DB_QUICK_MAX:-2}
DB_WATCH_SECS=${DB_WATCH_SECS:-900}

db_log() {
    echo "veradroid-mini-boot: $*" > /dev/kmsg 2>/dev/null || true
    [ -d "$DB_LOGS" ] && echo "[$(date '+%F %T' 2>/dev/null || echo boot)] $*" >> "$DB_LOGS/direct-boot.log" 2>/dev/null
    return 0
}
db_num() { case "$1" in ''|*[!0-9]*) echo 0 ;; *) echo "$1" ;; esac; }

# 返回 0：该逃生了（已经把 direct-boot.on 关掉）；返回 1：正常往下开机
db_escape_check() {
    _de_now=$(db_num "${DB_NOW:-$(date +%s 2>/dev/null)}")
    _de_last=$(db_num "$(cat "$DB_STATE/boot-last-ts" 2>/dev/null)")
    _de_q=$(db_num "$(cat "$DB_STATE/boot-quick-count" 2>/dev/null)")
    if [ "$_de_last" -gt 0 ] && [ "$_de_now" -ge "$_de_last" ] && [ $((_de_now - _de_last)) -lt "$DB_QUICK_SECS" ]; then
        _de_q=$((_de_q + 1))
    else
        _de_q=0
    fi
    echo "$_de_now" > "$DB_STATE/boot-last-ts" 2>/dev/null
    if [ "$_de_q" -ge "$DB_QUICK_MAX" ]; then
        echo 0 > "$DB_STATE/boot-quick-count" 2>/dev/null
        db_escape_off "$((_de_q + 1)) boots within ${DB_QUICK_SECS}s"
        return 0
    fi
    echo "$_de_q" > "$DB_STATE/boot-quick-count" 2>/dev/null
    sync 2>/dev/null
    return 1
}
# 关掉 direct-boot（下次开机走原生 Kindle），记原因
db_escape_off() {
    rm -f "$DB_STATE/direct-boot.on" "$DB_W/direct-boot.active" 2>/dev/null
    echo 0 > "$DB_STATE/boot-fail-count" 2>/dev/null
    echo "$(date '+%F %T' 2>/dev/null) $1" >> "$DB_STATE/direct-boot-escape.log" 2>/dev/null
    sync 2>/dev/null
    db_log "escape: $1 -> direct-boot.on removed, back to stock Kindle"
}
# 把 Kindle 界面起回来（direct-boot 任务已经把 framework / kppmainapp 停了）
db_escape_kindle() {
    for _de_p in vdkaf vdkaf-sf; do killall "$_de_p" 2>/dev/null; done
    for _de_s in framework kppmainapp; do
        rm -f "/var/run/upstart/$_de_s.restarts" "/var/local/upstart/$_de_s.restarts" 2>/dev/null
        initctl start "$_de_s" >/dev/null 2>&1 || true
    done
    return 0
}
# 后台看守：到点还没确认开机成功，就关掉 direct-boot、完整停掉 Mini、恢复 Kindle 界面。$1 = return-kindle.sh
db_escape_watch() {
    _de_t=0
    while [ "$_de_t" -lt "$DB_WATCH_SECS" ]; do
        [ -f "$DB_W/direct-boot.ok" ] && return 0
        [ -f "$DB_W/booted" ] && return 0
        [ -f "$DB_W/direct-boot.active" ] || return 0   # 用户已经自己回 Kindle
        sleep 5; _de_t=$((_de_t + 5))
    done
    [ -f "$DB_W/direct-boot.ok" ] && return 0
    [ -f "$DB_W/booted" ] && return 0
    db_escape_off "no healthy boot after ${DB_WATCH_SECS}s"
    if [ -n "$1" ] && [ -f "$1" ]; then sh "$1" >/dev/null 2>&1 || db_escape_kindle; else db_escape_kindle; fi
    return 0
}
