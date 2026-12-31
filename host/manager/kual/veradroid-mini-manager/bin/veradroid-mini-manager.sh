#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# KUAL entry wrapper for VeraDroid Mini Unified Manager
# 选用哪一份管理器：插件自带的优先，它不认识这次的参数时才用装在 Kindle 上的（见下）。
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH; export PATH
case "$0" in */*) SELF_DIR=${0%/*} ;; *) SELF_DIR=. ;; esac
# 每点一次记几行（#411：KUAL 里点了就“闪退”、没有任何日志）。写在 USB 盘根目录 veradroid-mini-kual.log（和 VeraDroid-Mini 插件同一个文件），
# 写不了（不是 root）就退到 /tmp。只记时间、哪一项、uid、固件、选了哪个管理器，不记序列号。超过 64 KB 只留最后 300 行。
VD_KUAL_LOG=${VD_KUAL_LOG:-/mnt/us/veradroid-mini-kual.log}
kual_log() {
    { printf '%s %s[%s] uid=%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "${0##*/}" "$$" "$(id -u 2>/dev/null)" "$*" >> "$VD_KUAL_LOG"; } 2>/dev/null \
        || { printf '%s %s[%s] uid=%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "${0##*/}" "$$" "$(id -u 2>/dev/null)" "$*" >> /tmp/veradroid-mini-kual.log; } 2>/dev/null || true
}
[ -f "$VD_KUAL_LOG" ] && [ "$(wc -c < "$VD_KUAL_LOG")" -gt 65536 ] 2>/dev/null \
    && { tail -n 300 "$VD_KUAL_LOG" > "$VD_KUAL_LOG.t" && mv -f "$VD_KUAL_LOG.t" "$VD_KUAL_LOG"; } 2>/dev/null
kual_log "tap: args='$*' self=$0 pwd=$(pwd 2>/dev/null) kernel=$(uname -r 2>/dev/null) fw='$(head -n 1 /etc/prettyversion.txt 2>/dev/null)' su_env=${VD_MGR_SU:-}"
# 不是 root（KUAL 用框架用户跑）：先找一个真能给 root 的 su（su -c 'id -u' 得 0），再 exec 过去，退出码原样带回。
# 以前是 `su -c ... && exit 0`，管理器自己失败（比如更新失败返回 1）也被当成“这个 su 不行”，换下一个 su 再跑一遍，最后还画“需要 root”盖掉真正的错误。
if [ "$(id -u 2>/dev/null)" != 0 ]; then
    if [ -z "${VD_MGR_SU:-}" ]; then
        SELF=$0; case "$SELF" in /*) ;; *) SELF="$(pwd)/$SELF" ;; esac
        q=; for a in "$@"; do q="$q '$(printf '%s' "$a" | sed "s/'/'\\\\''/g")'"; done
        for su in /var/local/mkk/su /var/local/kmc/bin/su /var/local/kmc/kindlehf/bin/su /usr/bin/su /bin/su; do
            [ -x "$su" ] || continue
            suid=$("$su" -c 'id -u' </dev/null 2>/dev/null)
            kual_log "su $su: id -u -> '$suid'"
            [ "$suid" = 0 ] || continue   # 能跑但不给 root 的 su 跳过
            kual_log "re-run as root via $su"
            exec "$su" -c "VD_MGR_SU=1 sh '$SELF'$q" </dev/null
        done
    fi
    kual_log "not root and no su gives root: show 'needs root', exit 1"
    eips 1 2 "VeraDroid Mini manager: root needed (is the jailbreak active?)" >/dev/null 2>&1; sleep 6; exit 1
fi
supports() { # 管理器文件 参数
    [ -r "$1" ] || return 1
    [ -z "${2:-}" ] && return 0
    grep -q -e "$2)" -e "$2|" "$1" 2>/dev/null
}
# 插件自带的那份优先：没有哪个安装器会更新 veradroid/manager/ 里的副本，那里的只可能是更旧的（1.0.0 点一下就彻底卸载、在线更新卡死）。
# 自带的不认识这个参数（插件比装着的旧）才用装在 Kindle 上的。
for m in "$SELF_DIR/../veradroid-mini-manager.sh" "$SELF_DIR/veradroid-mini-manager-core.sh" "$SELF_DIR/../../../veradroid-mini-manager.sh" \
         /mnt/base-us/veradroid-mini/manager/veradroid-mini-manager.sh /mnt/us/veradroid-mini/manager/veradroid-mini-manager.sh; do
    supports "$m" "${1:-}" && { kual_log "manager $m"; exec /bin/sh "$m" "$@"; }
done
for m in "$SELF_DIR/../veradroid-mini-manager.sh" /mnt/base-us/veradroid-mini/manager/veradroid-mini-manager.sh; do
    [ -r "$m" ] && { kual_log "manager $m (does not know '${1:-}')"; exec /bin/sh "$m" "$@"; }
done
echo "veradroid-mini-manager.sh not found" >&2
kual_log "no manager script found next to $0: exit 1"
eips 1 2 "VeraDroid Mini manager: script missing, reinstall the KUAL plugin" >/dev/null 2>&1
exit 1
