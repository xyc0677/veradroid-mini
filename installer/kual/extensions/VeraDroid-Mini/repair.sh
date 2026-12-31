#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# KUAL action: Run VeraDroid Mini diagnostics & repair (and upload logs if online).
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
SYS=/mnt/base-us/system/veradroid-mini
SHM=/dev/shm/veradroid-mini
DOC=/mnt/us/documents
REPAIR_URL=${MINI_REPAIR_URL:-https://veradroid.wenjin.jp/static/VeraDroid-Mini-Repair.sh}

_tmp="/tmp/veradroid-mini-repair.sh"
if command -v curl >/dev/null 2>&1; then
    for _tls in "" "-k"; do
        if curl -fsSL $_tls --speed-time 20 --speed-limit 1024 --connect-timeout 10 --max-time 60 "$REPAIR_URL" -o "$_tmp.part" && [ -s "$_tmp.part" ] && sh -n "$_tmp.part"; then
            mv -f "$_tmp.part" "$_tmp"
            chmod 755 "$_tmp"
            kual_log "downloaded repair script, running it"
            exec sh "$_tmp"
        fi
    done
    rm -f "$_tmp.part"
fi

# 下载不到再用 Kindle 里留着的：先用随程序装的那份（版本和装着的 Mini 一致），书库里的可能是很久以前拷进去的
for _cand in "$VD/entries/VeraDroid-Mini-Repair.sh" "$DOC/VeraDroid-Mini-Repair.sh" "/mnt/base-us/documents/VeraDroid-Mini-Repair.sh"; do
    if [ -f "$_cand" ]; then
        kual_log "download failed, running local $_cand"
        exec sh "$_cand"
    fi
done

# BEGIN vd_swap_orphan
# 系统盘被延迟卸载（umount -l）时它上面的交换文件还开着：/proc/swaps 里只剩盘内的相对路径（如 /vdswap.img），按这个路径
# swapoff 找不到文件，没有任何进程占着盘，loop 却一直摘不掉，下次安装 / 启动报“无法挂载系统镜像”（#448/#450，KPW4 491 MB）。
# 办法同安装器的 vd_sys_reclaim（S21）：把同一个 loop 再挂到临时目录（内核给的是同一个文件系统），从那里 swapoff，再卸掉临时目录。
# vd_swap_orphan_off <镜像文件名> [日志命令]：只处理“路径已不存在”的交换文件、只看后备文件名是这个镜像的 loop；
# 返回 0 = 没有剩下这样的交换文件。独立的一段（不依赖 common.sh），stop / 修复脚本里各有一份一样的（tests 里核对一致）
vd_swap_orphan_off() {
    so_img=$1; so_lg=${2:-:}
    # 同一棵摘下来的树上还有嵌套 loop（S24 / #456：插 USB 时 Kindle 把整个 /mnt/base-us 摘走，system.sqsh 的 loopd1 只剩盘内相对路径
    # /system.sqsh）：它开着系统盘里的文件（vdloop 模式 1 还直接用着系统盘的块设备），系统盘的 loop 就一直摘不掉、也没有任何进程占着。
    # 只摘“路径已不存在”的 *.sqsh、上面没挂文件系统的（Kindle 自己的 sqsh 路径都在）。
    for so_b in /sys/block/loop*/loop/backing_file; do
        so_f=; read -r so_f < "$so_b" 2>/dev/null || continue
        case "$so_f" in /*.sqsh|/*.sqsh.new) [ -e "$so_f" ] && continue ;; *) continue ;; esac
        so_x=${so_b%/loop/backing_file}; so_x=${so_x##*/}
        so_dv=/dev/$so_x; [ -b "$so_dv" ] || so_dv=/dev/loop/${so_x#loop}
        grep -q "^$so_dv " /proc/mounts 2>/dev/null && continue
        losetup -d "$so_dv" 2>/dev/null && $so_lg "swap orphan: detached nested loop $so_x ($so_f: its disk is no longer mounted)"
    done
    so_gone=
    for so_s in $(awk 'NR > 1 && $2 == "file" { print $1 }' /proc/swaps 2>/dev/null); do
        case "$so_s" in /*) [ -e "$so_s" ] || so_gone="$so_gone $so_s" ;; esac
    done
    [ -n "$so_gone" ] || return 0
    $so_lg "swap orphan: swap files whose disk is no longer mounted:$so_gone"
    so_tm=/tmp/vd-swap-orphan.$$
    for so_b in /sys/block/loop*/loop/backing_file; do
        [ -n "$so_gone" ] || break
        so_f=; read -r so_f < "$so_b" 2>/dev/null || continue
        case "$so_f" in */"$so_img") ;; *) continue ;; esac
        so_x=${so_b%/loop/backing_file}; so_x=${so_x##*/}
        so_dv=/dev/$so_x; [ -b "$so_dv" ] || so_dv=/dev/loop/${so_x#loop}
        mkdir -p "$so_tm" 2>/dev/null || break
        if ! mount "$so_dv" "$so_tm" 2>/dev/null; then rmdir "$so_tm" 2>/dev/null; $so_lg "swap orphan: cannot mount $so_dv again"; continue; fi
        so_left=
        for so_s in $so_gone; do
            if [ -e "$so_tm$so_s" ] && swapoff "$so_tm$so_s" 2>/dev/null; then $so_lg "swap orphan: $so_s on $so_x ($so_f) off"
            else so_left="$so_left $so_s"; fi
        done
        so_gone=$so_left
        umount "$so_tm" 2>/dev/null || umount -l "$so_tm" 2>/dev/null || true
        rmdir "$so_tm" 2>/dev/null || true
    done
    [ -z "$so_gone" ] && return 0
    $so_lg "swap orphan: still on:$so_gone"
    return 1
}
# END vd_swap_orphan
# Offline inline fallback repair
kual_log "no repair script: inline offline repair"
[ -f "$VD/boot/stop.sh" ] && sh "$VD/boot/stop.sh" >/dev/null 2>&1 || true
rm -rf "$SHM" /tmp/veradroid-mini-stop.pid 2>/dev/null || true
swapoff "$SYS/vdswap.img" 2>/dev/null || true
vd_swap_orphan_off veradroid-mini-sys.img kual_log || true
# 交换文件还开着时不延迟卸载（#448/#450：卸了它就只剩相对路径、谁也关不掉）
grep -q " $SYS " /proc/mounts 2>/dev/null && { umount "$SYS" 2>/dev/null || { grep -q "^$SYS/" /proc/swaps 2>/dev/null || umount -l "$SYS" 2>/dev/null; } || true; }
mkdir -p "$VD/state" 2>/dev/null || true
echo 0 > "$VD/state/boot-fail-count" 2>/dev/null || true
touch "$VD/state/boot-kindle-once" 2>/dev/null || true
if command -v eips >/dev/null 2>&1; then
    eips -c >/dev/null 2>&1 || true
    eips 1 4 "VeraDroid Mini inline repair done (offline)." >/dev/null 2>&1 || true
fi
sleep 5
exit 0
