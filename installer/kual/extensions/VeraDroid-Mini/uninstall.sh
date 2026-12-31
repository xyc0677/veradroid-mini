#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# KUAL action: Uninstall VeraDroid Mini (100% isolated from full VeraDroid).
trap '' PIPE
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH

# 每点一次记几行（#411：KUAL 里点了就“闪退”、屏幕上什么都没留下，官网也收不到日志，没法知道脚本跑到了哪一步）。
# 写在 USB 盘根目录的 veradroid-mini-kual.log：插电脑就能看到、能附在反馈里；写不了（不是 root）就退到 /tmp。
# 只记时间、哪一项、uid、固件、走到哪一步，不记序列号。超过 64 KB 只留最后 300 行。
VD_KUAL_LOG=${VD_KUAL_LOG:-/mnt/us/veradroid-mini-kual.log}
kual_log() {
    { printf '%s %s[%s] uid=%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "${0##*/}" "$$" "$(id -u 2>/dev/null)" "$*" >> "$VD_KUAL_LOG"; } 2>/dev/null \
        || { printf '%s %s[%s] uid=%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "${0##*/}" "$$" "$(id -u 2>/dev/null)" "$*" >> /tmp/veradroid-mini-kual.log; } 2>/dev/null || true
}
[ -f "$VD_KUAL_LOG" ] && [ "$(wc -c < "$VD_KUAL_LOG")" -gt 65536 ] 2>/dev/null \
    && { tail -n 300 "$VD_KUAL_LOG" > "$VD_KUAL_LOG.t" && mv -f "$VD_KUAL_LOG.t" "$VD_KUAL_LOG"; } 2>/dev/null
kual_log "tap: args='$*' self=$0 pwd=$(pwd 2>/dev/null) kernel=$(uname -r 2>/dev/null) fw='$(head -n 1 /etc/prettyversion.txt 2>/dev/null)' su_env=${VD_MINI_SU:-}"

# 有的越狱 KUAL 用框架用户（不是 root）跑菜单命令：找一个真能给 root 的 su（su -c 'id -u' 得 0），exec 过去只跑一次，退出码原样带回
# （同完整版 KUAL 插件；以前用 /tmp 里的标记文件判断“重跑起来没有”，root 建的标记普通用户删不掉会留下）。VD_MINI_SU 防止来回套。
if [ "$(id -u 2>/dev/null)" != 0 ]; then
    if [ -z "${VD_MINI_SU:-}" ]; then
        _self=$0; case "$_self" in /*) ;; *) _self="$(pwd)/$_self" ;; esac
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

VD=/mnt/base-us/veradroid-mini
DOC=/mnt/us/documents

# 先用随程序装的那份（和装着的 Mini 同一版）；书库里的可能是很久以前拷进去的旧卸载器
for _cand in "$VD/entries/VeraDroid-Mini-Uninstall.sh" "$DOC/VeraDroid-Mini-Uninstall.sh" "/mnt/base-us/documents/VeraDroid-Mini-Uninstall.sh"; do
    if [ -f "$_cand" ]; then
        kual_log "running uninstaller $_cand"
        exec sh "$_cand"
    fi
done

if [ -f "$VD/boot/uninstall.sh" ]; then
    # 书库卸载入口不在时也要点两次（10 秒后、2 分钟内再点一次）：这条路径是 VD_PURGE=1，微信读书的数据一起删。
    # 以前点一下就删（2026-12-17）
    CF=/tmp/vd-mini-kual-uninstall.confirm
    now=$(date +%s 2>/dev/null || echo 0); t0=$(cat "$CF" 2>/dev/null | tr -cd '0-9'); rm -f "$CF"
    if [ -z "$t0" ] || [ $((now - t0)) -lt 10 ] || [ $((now - t0)) -gt 120 ]; then
        echo "$now" > "$CF"
        if command -v eips >/dev/null 2>&1; then
            eips -c >/dev/null 2>&1 || true
            eips 1 4 "Uninstall VeraDroid Mini (WeRead data is removed too)?" >/dev/null 2>&1 || true
            eips 1 6 "Tap this menu item AGAIN in 10 s - 2 min to confirm." >/dev/null 2>&1 || true
            eips 1 8 "To keep books/account: KUAL > VeraDroid Mini manager." >/dev/null 2>&1 || true
        fi
        sleep 5
        exit 0
    fi
    kual_log "confirmed: VD_PURGE=1 $VD/boot/uninstall.sh"
    cp "$VD/boot/uninstall.sh" /tmp/veradroid-mini-uninstall.sh 2>/dev/null || true
    cd / && VD_PURGE=1 sh /tmp/veradroid-mini-uninstall.sh </dev/null >/dev/null 2>&1 || true
    rm -f /tmp/veradroid-mini-uninstall.sh      # 结果它自己写在屏上，然后回 Kindle 主页
    exit 0
fi

if command -v eips >/dev/null 2>&1; then
    eips -c >/dev/null 2>&1 || true
    eips 1 4 "VeraDroid Mini is already uninstalled." >/dev/null 2>&1 || true
fi
sleep 5
exit 0
