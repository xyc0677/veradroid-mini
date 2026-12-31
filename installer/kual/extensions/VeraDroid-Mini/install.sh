#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# KUAL action: Install or update VeraDroid Mini (online or offline).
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
BS_URL=${MINI_BOOTSTRAP_URL:-https://veradroid.wenjin.jp/static/bootstrap-mini.sh}
BS_MIRROR=${MINI_BOOTSTRAP_MIRROR:-https://dl.wenjin.jp/static/bootstrap-mini.sh}

lipc-set-prop com.lab126.powerd preventScreenSaver 1 2>/dev/null || true
trap 'lipc-set-prop com.lab126.powerd preventScreenSaver 0 2>/dev/null || true' EXIT

mkdir -p "$VD/logs" "$VD/tmp" 2>/dev/null || true
B="$VD/tmp/bootstrap-mini.sh"
if command -v eips >/dev/null 2>&1; then
    eips -c >/dev/null 2>&1 || true
    eips 1 4 "Downloading VeraDroid Mini installer..." >/dev/null 2>&1 || true
fi

# 先下载官网最新的安装器；下载不了才用 Kindle 里留着的（留着的可能是很久以前的旧版：2026-12-13 群反馈“每次都从旧版本重装”）
_ok=0
for _u in "$BS_MIRROR" "$BS_URL"; do
    for _tls in "" "-k"; do
        if curl -fsSL $_tls --speed-time 25 --speed-limit 2048 --retry 1 --connect-timeout 15 --max-time 120 "$_u" -o "$B.part" && [ -s "$B.part" ] && sh -n "$B.part"; then
            _ok=1
            break 2
        fi
    done
done

if [ "$_ok" = 1 ]; then
    mv -f "$B.part" "$B"
    chmod 755 "$B"
    kual_log "downloaded installer ok, running $B"
    exec sh "$B"
fi

rm -f "$B.part"
for _l in "$DOC/VeraDroid-Mini-Install.sh" "$DOC/bootstrap-mini.sh" "/mnt/base-us/documents/bootstrap-mini.sh"; do
    if [ -f "$_l" ]; then
        command -v eips >/dev/null 2>&1 && eips 1 6 "No network: using the installer already on the Kindle" >/dev/null 2>&1
        kual_log "download failed, running local $_l"
        exec sh "$_l"
    fi
done
if command -v eips >/dev/null 2>&1; then
    eips -c >/dev/null 2>&1 || true
    eips 1 4 "Failed to download bootstrap-mini.sh. Check Wi-Fi or use offline package." >/dev/null 2>&1 || true
fi
kual_log "download failed and no local installer: exit 1"
sleep 8
exit 1
