#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# KUAL 菜单“在线更新到最新版”：和书库里的“VeraDroid Mini 更新”（#571）是同一个程序 $VD/boot/library-update.sh，
# 只下载变了的部分，不重装。能不能更新、进度、结果都由它用中文画在屏幕上，日志在 veradroid-mini/logs/library-update.log。
#  - 冻结着（返回 Kindle 后的默认状态）或没在运行：直接更新；正在运行不更新（KUAL 打得开时一般不会是这个状态）。
#  - 装着的版本太老、还没有这个程序：改走“安装 / 重装”（install.sh，下载安装器，保留数据）。
#  - 没装 Mini：只提示一句，不下载任何东西。
trap '' PIPE HUP
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH

# 每点一次记几行（同 start.sh，#411）：USB 盘根目录的 veradroid-mini-kual.log，写不了退到 /tmp。只记时间、哪一步，不记序列号
VD_KUAL_LOG=${VD_KUAL_LOG:-/mnt/us/veradroid-mini-kual.log}
kual_log() {
    { printf '%s %s[%s] uid=%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "${0##*/}" "$$" "$(id -u 2>/dev/null)" "$*" >> "$VD_KUAL_LOG"; } 2>/dev/null \
        || { printf '%s %s[%s] uid=%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "${0##*/}" "$$" "$(id -u 2>/dev/null)" "$*" >> /tmp/veradroid-mini-kual.log; } 2>/dev/null || true
}
[ -f "$VD_KUAL_LOG" ] && [ "$(wc -c < "$VD_KUAL_LOG")" -gt 65536 ] 2>/dev/null \
    && { tail -n 300 "$VD_KUAL_LOG" > "$VD_KUAL_LOG.t" && mv -f "$VD_KUAL_LOG.t" "$VD_KUAL_LOG"; } 2>/dev/null
kual_log "tap: args='$*' self=$0 pwd=$(pwd 2>/dev/null) kernel=$(uname -r 2>/dev/null) fw='$(head -n 1 /etc/prettyversion.txt 2>/dev/null)' su_env=${VD_MINI_SU:-}"

_self=$0; case "$_self" in /*) ;; *) _self="$(pwd)/$_self" ;; esac
# 不是 root：找一个真能给 root 的 su 重跑一次（同 start.sh）
if [ "$(id -u 2>/dev/null)" != 0 ]; then
    if [ -z "${VD_MINI_SU:-}" ]; then
        for _su in /var/local/mkk/su /var/local/kmc/bin/su /var/local/kmc/kindlehf/bin/su /usr/bin/su /bin/su; do
            [ -x "$_su" ] || continue
            _suid=$("$_su" -c 'id -u' </dev/null 2>/dev/null)
            kual_log "su $_su: id -u -> '$_suid'"
            [ "$_suid" = 0 ] || continue
            kual_log "re-run as root via $_su"
            exec "$_su" -c "VD_MINI_SU=1 sh '$_self'" </dev/null
        done
    fi
    kual_log "not root and no su gives root: show 'needs root', exit 1"
    if command -v eips >/dev/null 2>&1; then
        eips -c >/dev/null 2>&1 || true
        eips 1 4 "VeraDroid Mini needs root: KUAL runs it as a normal user." >/dev/null 2>&1 || true
        eips 1 6 "Re-run the jailbreak hotfix, or use the library entries." >/dev/null 2>&1 || true
    fi
    sleep 6
    exit 1
fi

VD=${VD:-/mnt/base-us/veradroid-mini}
[ -f "$VD/boot/veradroid.sh" ] || VD=/mnt/us/veradroid-mini
if [ ! -f "$VD/boot/veradroid.sh" ]; then
    kual_log "not installed (no boot/veradroid.sh): exit 1"
    if command -v eips >/dev/null 2>&1; then
        eips -c >/dev/null 2>&1 || true
        eips 1 4 "VeraDroid Mini is not installed." >/dev/null 2>&1 || true
        eips 1 6 "Use 'Install' in this menu first." >/dev/null 2>&1 || true
    fi
    sleep 5
    exit 1
fi

LU=$VD/boot/library-update.sh
if [ -f "$LU" ] && sh -n "$LU" 2>/dev/null; then
    kual_log "run $LU"
    sleep 1                                   # KUAL 关菜单、Kindle 重画主页要一点时间，不然第一屏提示被盖掉
    cd / 2>/dev/null
    VD=$VD sh "$LU" </dev/null >/dev/null 2>&1; rc=$?
    kual_log "library-update.sh rc=$rc: $(tail -n 1 "$VD/logs/library-update.log" 2>/dev/null)"
    exit $rc
fi
# 装着的版本还没有书库更新程序（0.4.114 及以前）：用安装器更新，数据保留
kual_log "no usable $LU: falling back to install.sh"
exec /bin/sh "${_self%/*}/install.sh"
