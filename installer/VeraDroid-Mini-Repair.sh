#!/bin/sh
# Name: VeraDroid Mini 排障自检
# Author: ajie / wenjin.jp
# DontUseFBInk
# VD_REPAIR_REV=2026122901
#
# Safe, non-destructive diagnostic & repair scriptlet for VeraDroid Mini.
# 100% isolated: NEVER deletes user books, Android data, or full VeraDroid.
{
trap '' PIPE
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH

VD=/mnt/base-us/veradroid-mini
SYS=/mnt/base-us/system/veradroid-mini
SYSTEM_IMG=/mnt/base-us/veradroid-mini-sys.img
SHM=/dev/shm/veradroid-mini
US_ROOT=/mnt/us
[ -d "$US_ROOT" ] || US_ROOT=/mnt/base-us
APK_DIR="$US_ROOT/veradroid-mini-apks"
DIAG_FILE="$US_ROOT/veradroid-mini-diag.txt"

# 诊断上传只发匿名 ID：保留前 6 位（机型代码，用来认机型），其余换成加盐哈希。以前直接发完整序列号（2026-12-07 审计）
vd_diag_anon_id() {
    _va_r=$1
    case "$_va_r" in ''|unknown|mini-unknown) printf '%s\n' "$_va_r"; return 0 ;; esac
    [ "${#_va_r}" -le 8 ] && { printf '%s\n' "$_va_r"; return 0; }
    _va_h=$(printf 'veradroid-diag:%s' "$_va_r" | sha256sum 2>/dev/null | cut -c1-10)
    [ -n "$_va_h" ] || _va_h=$(printf 'veradroid-diag:%s' "$_va_r" | md5sum 2>/dev/null | cut -c1-10)
    [ -n "$_va_h" ] || _va_h=x
    printf '%s%s\n' "$(printf '%s' "$_va_r" | cut -c1-6)" "$_va_h"
}
screen() {
    eips -c >/dev/null 2>&1 || true
    fb=
    # 用户存储是 noexec 挂载的（启动 Mini 时才改成可执行）：开机后还没启动过 Mini 时 $VD/bin/fbink 原地跑不了（Permission denied），
    # 没装别的 fbink 的机器上就只剩 eips 的英文。跑不了就拷到 /var/tmp（内存盘；和管理器用同一个文件名，只留一份）再试
    fbt=${VD_FBINK_TMP:-/var/tmp/vd-mini-mgr-fbink}
    for c in "$fbt" "$VD/bin/fbink" "$(command -v fbink 2>/dev/null || true)" /var/local/kmc/bin/fbink /mnt/us/libkh/bin/fbink; do
        [ -n "$c" ] && [ -x "$c" ] || continue
        "$c" -e >/dev/null 2>&1 && { fb=$c; break; }
        [ "$c" = "$fbt" ] && continue
        cp -f "$c" "$fbt" 2>/dev/null && chmod 755 "$fbt" 2>/dev/null && "$fbt" -e >/dev/null 2>&1 && { fb=$fbt; break; }
    done
    ft=
    for c in /usr/java/lib/fonts/STHeitiMedium.ttf /usr/java/lib/fonts/STSongMedium.ttf /usr/java/lib/fonts/MYingHeiSMedium.ttf; do
        [ -f "$c" ] && { ft=$c; break; }
    done
    txt=$(printf '%s\n' "$@")
    if [ -n "$fb" ] && [ -n "$ft" ] && "$fb" -q -c -t regular="$ft",px=24,top=36,left=28,right=28 "$txt" >/dev/null 2>&1; then
        return 0
    fi
    r=1
    for l in "$@"; do
        eips 1 "$r" "$l" >/dev/null 2>&1 || true
        r=$((r + 2))
    done
}

screen "VeraDroid Mini 排障自检运行中..." \
    "正在安全停止残留容器、清理锁并收集诊断信息，请稍候..." \
    "Running VeraDroid Mini diagnostics & repair..."

# 老机型（3.0 内核）的系统盘是 ext3、没有 ext4 驱动。卡死后长按重启，日志没收尾，mount -o ro,loop 会被内核拒绝（loop 设备只读，
# 没法恢复；ext3 的 noload 在这个内核上也挂不上），最需要日志的时候一份都带不回来（12-29 KT2 诊断）。
# loop 设备可写、文件系统只读挂：内核先把日志收尾（下次启动本来也会做）再挂上。
_RO_LOOP=""
ro_ext3_mount() {
    for _rl in /dev/loop[0-9]* /dev/loop/[0-9]*; do
        [ -b "$_rl" ] && ! losetup "$_rl" >/dev/null 2>&1 || continue
        losetup "$_rl" "$SYSTEM_IMG" >/dev/null 2>&1 || continue
        if mount -t ext3 -o ro "$_rl" "$_TMP_RO_MNT" >/dev/null 2>&1; then _RO_LOOP="$_rl"; return 0; fi
        losetup -d "$_rl" >/dev/null 2>&1
        return 1
    done
    return 1
}

# Capture logs BEFORE stop.sh deletes $SHM logs or unmounts $SYS.
# If $SYS is not currently mounted, temporarily mount $SYSTEM_IMG read-only to grab logs.
LOG_TAIL=""
DIAG_STAGE=$(mktemp -d /tmp/mini-repair-diag.XXXXXX 2>/dev/null || echo "")
_SYS_SRC=""
_TMP_RO_MNT=""
if grep -q " $SYS " /proc/mounts 2>/dev/null; then
    _SYS_SRC="$SYS"
elif [ -f "$SYSTEM_IMG" ]; then
    _TMP_RO_MNT=$(mktemp -d /tmp/mini-repair-sysro.XXXXXX 2>/dev/null || echo "")
    if [ -n "$_TMP_RO_MNT" ]; then
        if mount -t ext4 -o ro,loop,noload "$SYSTEM_IMG" "$_TMP_RO_MNT" >/dev/null 2>&1 \
            || mount -o ro,loop "$SYSTEM_IMG" "$_TMP_RO_MNT" >/dev/null 2>&1 || ro_ext3_mount; then
            _SYS_SRC="$_TMP_RO_MNT"
        else
            rmdir "$_TMP_RO_MNT" 2>/dev/null || true
            _TMP_RO_MNT=""
        fi
    fi
fi

if [ -n "$_SYS_SRC" ] && [ -r "$_SYS_SRC/veradroid.log" ]; then
    LOG_TAIL=$(tail -n 40 "$_SYS_SRC/veradroid.log" 2>/dev/null || true)
    [ -n "$DIAG_STAGE" ] && tail -c 524288 "$_SYS_SRC/veradroid.log" > "$DIAG_STAGE/veradroid.log" 2>/dev/null || true
elif [ -r "$VD/logs/veradroid.log" ]; then
    LOG_TAIL=$(tail -n 40 "$VD/logs/veradroid.log" 2>/dev/null || true)
    [ -n "$DIAG_STAGE" ] && tail -c 524288 "$VD/logs/veradroid.log" > "$DIAG_STAGE/veradroid.log" 2>/dev/null || true
fi
if [ -n "$DIAG_STAGE" ]; then
    for _ll in "${_SYS_SRC:+$_SYS_SRC/veradroid-last.log}" "$VD/logs/veradroid-last.log"; do
        if [ -n "$_ll" ] && [ -r "$_ll" ]; then
            tail -c 307200 "$_ll" > "$DIAG_STAGE/veradroid-last.log" 2>/dev/null || true
            break
        fi
    done
    [ -r "$SHM/input.log" ] && tail -c 131072 "$SHM/input.log" > "$DIAG_STAGE/input.log" 2>/dev/null || true
    [ -r "$SHM/input.err" ] && tail -c 65536 "$SHM/input.err" > "$DIAG_STAGE/input.err" 2>/dev/null || true
    [ -r "$SHM/epd.log" ] && tail -c 262144 "$SHM/epd.log" > "$DIAG_STAGE/epd.log" 2>/dev/null || true
    [ -r "$VD/logs/start.log" ] && tail -c 131072 "$VD/logs/start.log" > "$DIAG_STAGE/start.log" 2>/dev/null || true
    [ -r "$VD/logs/install.log" ] && tail -c 262144 "$VD/logs/install.log" > "$DIAG_STAGE/install.log" 2>/dev/null || true
    # KUAL 插件 / 管理器每点一次的记录（#411：KUAL 里点了就“闪退”时看脚本走到了哪一步、是不是 root、试了哪些 su）
    for _kl in /mnt/us/veradroid-mini-kual.log /tmp/veradroid-mini-kual.log; do [ -r "$_kl" ] && tail -c 32768 "$_kl" >> "$DIAG_STAGE/kual.log" 2>/dev/null || true; done
    [ -r "$VD/state/boot-fail.log" ] && tail -c 65536 "$VD/state/boot-fail.log" > "$DIAG_STAGE/boot-fail.log" 2>/dev/null || true
    for _bs in $(ls -t "$VD/state"/boot-stall-*.txt 2>/dev/null | head -n 3); do
        [ -r "$_bs" ] && tail -c 131072 "$_bs" > "$DIAG_STAGE/$(basename "$_bs")" 2>/dev/null || true
    done
    for _ls in "$VD/last-stop.log" "$VD/logs/last-stop.log" /tmp/veradroid-mini-stop.log; do
        if [ -r "$_ls" ]; then
            tail -c 65536 "$_ls" > "$DIAG_STAGE/last-stop.log" 2>/dev/null || true
            break
        fi
    done
    # 回到 Kindle 的过程：stop.sh 自己的日志（/tmp，重启就没了）和冷启动那几步（USB 存储里，长按重启后还在；#116）
    if [ -r /tmp/veradroid-mini-stop.log ]; then tail -c 131072 /tmp/veradroid-mini-stop.log > "$DIAG_STAGE/stop-run.log" 2>/dev/null || true
    elif [ -r "$VD/logs/stop-run.log" ]; then cp "$VD/logs/stop-run.log" "$DIAG_STAGE/stop-run.log" 2>/dev/null || true; fi   # 重启过：stop.sh 存下的那份（S22）
    [ -r "$VD/logs/kindle-return.log" ] && tail -c 32768 "$VD/logs/kindle-return.log" > "$DIAG_STAGE/kindle-return.log" 2>/dev/null || true
    # 进出屏保的详细记录（锁屏后解不开时看它：powerd 每次轮询到的状态、核对补做；#192）
    for _sl in sleep.log.1 sleep.log; do [ -r "$VD/logs/$_sl" ] && tail -c 32768 "$VD/logs/$_sl" > "$DIAG_STAGE/$_sl" 2>/dev/null || true; done
    [ -r /proc/last_kmsg ] && tail -c 262144 /proc/last_kmsg > "$DIAG_STAGE/last_kmsg.txt" 2>/dev/null || true
    if [ -d /sys/fs/pstore ]; then
        for _ps in /sys/fs/pstore/*; do
            [ -f "$_ps" ] && [ -r "$_ps" ] && [ -s "$_ps" ] || continue
            mkdir -p "$DIAG_STAGE/pstore" 2>/dev/null || true
            tail -c 131072 "$_ps" > "$DIAG_STAGE/pstore/$(basename "$_ps")" 2>/dev/null || true
        done
    fi
    if [ -n "$_SYS_SRC" ]; then
        [ -r "$_SYS_SRC/device-id" ] && cp -f "$_SYS_SRC/device-id" "$DIAG_STAGE/.device-id" 2>/dev/null || true
        [ -r "$_SYS_SRC/version" ] && cp -f "$_SYS_SRC/version" "$DIAG_STAGE/.version" 2>/dev/null || true
        [ -r "$_SYS_SRC/model" ] && cp -f "$_SYS_SRC/model" "$DIAG_STAGE/.model" 2>/dev/null || true
    fi
fi

# Cleanly unmount temporary read-only mount before running stop.sh
if [ -n "$_TMP_RO_MNT" ]; then
    umount "$_TMP_RO_MNT" 2>/dev/null || umount -l "$_TMP_RO_MNT" 2>/dev/null || true
    [ -n "$_RO_LOOP" ] && losetup -d "$_RO_LOOP" >/dev/null 2>&1
    rmdir "$_TMP_RO_MNT" 2>/dev/null || true
    _TMP_RO_MNT=""
fi

# 1. Safely stop any stuck Mini container, clean stale locks, swapoff & unmount $SYS
ACT_STOP="未发现 stop.sh（跳过）"
if [ -f "$VD/boot/stop.sh" ]; then
    if sh "$VD/boot/stop.sh" >/dev/null 2>&1; then
        ACT_STOP="已执行 stop.sh 安全停止容器"
    else
        ACT_STOP="已尝试 stop.sh（返回非零，已继续兜底清理）"
    fi
fi

# Clean stale /dev/shm/veradroid-mini locks and stray stop pid
rm -rf "$SHM" /tmp/veradroid-mini-stop.pid 2>/dev/null || true
ACT_LOCKS="已清理 /dev/shm/veradroid-mini 残留锁"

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
# Ensure swapoff for vdswap.img and any mini swap file
ACT_SWAP="无活动 Mini Swap"
for sw in "$SYS/vdswap.img" /mnt/base-us/veradroid-mini-swap /mnt/base-us/veradroid-mini-swap.img; do
    if grep -q "$sw" /proc/swaps 2>/dev/null; then
        sync; echo 3 > /proc/sys/vm/drop_caches 2>/dev/null
        if swapoff "$sw" 2>/dev/null; then ACT_SWAP="已关闭 $sw"; else ACT_SWAP="警告：$sw 关不掉"; fi
    fi
done
# 系统盘已经延迟卸载、交换文件只剩相对路径（/vdswap.img）的（#448/#450）
_so_out=$(vd_swap_orphan_off veradroid-mini-sys.img echo 2>&1)
case "$_so_out" in *"still on"*) ACT_SWAP="警告：系统盘上的交换文件关不掉（请重启 Kindle）" ;; *" off"*) ACT_SWAP="已关闭残留的交换文件（系统盘已卸下）" ;; esac
[ -n "$_so_out" ] && [ -n "${DIAG_STAGE:-}" ] && printf '%s\n' "$_so_out" >> "$DIAG_STAGE/swap-orphan.log" 2>/dev/null

# Ensure $SYS is unmounted cleanly & loop device detached
ACT_UMOUNT="$SYS 未挂载"
if grep -q " $SYS " /proc/mounts 2>/dev/null; then
    # 交换文件还开着时不延迟卸载：卸了它就只剩相对路径、谁也关不掉（#448/#450）；挂着的盘下次启动 / 安装还能正常关
    if umount "$SYS" 2>/dev/null || { ! awk -v s="$SYS/" 'NR > 1 && index($1, s) == 1 { f = 1 } END { exit !f }' /proc/swaps 2>/dev/null && umount -l "$SYS" 2>/dev/null; }; then
        ACT_UMOUNT="已安全卸载 $SYS"
    else
        ACT_UMOUNT="警告：$SYS 卸载未完全成功"
    fi
fi
for b in /sys/block/loop*/loop/backing_file; do
    [ -r "$b" ] || continue
    case "$(cat "$b" 2>/dev/null || true)" in
        *veradroid-mini-sys.img)
            l=${b%/loop/backing_file}; l=${l##*/}; n=${l#loop}
            losetup -d "/dev/loop$n" 2>/dev/null || losetup -d "/dev/loop/$n" 2>/dev/null || true
            ;;
    esac
done

# 2. Reset Direct-Boot safety flags
mkdir -p "$VD/state" 2>/dev/null || true
FAIL_CNT=0
if [ -r "$VD/state/boot-fail-count" ]; then
    raw_fc=$(tr -dc '0-9' < "$VD/state/boot-fail-count" 2>/dev/null || echo 0)
    [ -n "$raw_fc" ] && FAIL_CNT=$raw_fc
fi
echo 0 > "$VD/state/boot-fail-count" 2>/dev/null || true

ACT_DB="保留原有 Direct-Boot 状态（失败计数已归零）"
if [ "${MINI_DISABLE_DB:-0}" = "1" ] || [ "$FAIL_CNT" -ge 2 ]; then
    if [ -f "$VD/state/direct-boot.on" ]; then
        rm -f "$VD/state/direct-boot.on" 2>/dev/null || true
        ACT_DB="已关闭 direct-boot.on（原因：失败次数=$FAIL_CNT / 手动关闭）"
    else
        ACT_DB="失败计数已归零（原未开启 direct-boot.on）"
    fi
fi
touch "$VD/state/boot-kindle-once" 2>/dev/null || true

# 3. Ensure /mnt/us/veradroid-mini-apks/ exists
mkdir -p "$APK_DIR" 2>/dev/null || true

# 4. Collect model & system diagnostics
MODEL="unknown"
if [ -r "$VD/state/model" ]; then
    MODEL=$(cat "$VD/state/model" 2>/dev/null || echo unknown)
elif [ -r /proc/usid ]; then
    # 没有 state/model 时按序列号认（和管理工具 / 安装器同一张表的常见机型）；认不出就是 unknown。
    # 以前把 "USID:<前 6 位>" 当成机型上报，诊断里出现 mini-USIDG000WM 这种“机型”（2026-12-07 审计）
    _rp_u=$(tr -cd 'A-Za-z0-9' < /proc/usid 2>/dev/null)
    case "$(printf '%s' "$_rp_u" | cut -c4-6)" in
        33W|33X) MODEL=pw6 ;; 5R0|5R1|5R2|5R3|5R4|5R5|65N|65P|65Q) MODEL=pw7 ;;
        6HQ|6HR|6HN|6HP|5W6|5W5|56T|56S|56U|56V) MODEL=kt7 ;;
        4PG|4PE|4PL|4F8|4FA|454) MODEL=ks3 ;; 4VX|4PF|4PH|4F9|4FB|46P) MODEL=ksc ;;
    esac
    if [ "$MODEL" = unknown ]; then
        # 序列号表没收录的新批次（2026-12-09 巡检：KPW6 GR73H 报成 unknown）：按设备树认，和 settings.sh 同一张表
        case "$(tr '\0' ' ' < /proc/device-tree/compatible 2>/dev/null)" in
            *sangria*) MODEL=pw6 ;; *seabreeze*) MODEL=cs ;; *pw7*) MODEL=pw7 ;;
            *po8*|*prosecco*|*platpo8*|*kt7*|*kc2026*|*basic6*) MODEL=kt7 ;;
            *paloma*|*pa6*) MODEL=ks3 ;; *calvados*|*cs8*) MODEL=ksc ;; *malbec*) MODEL=pw5 ;;
            *rossini*) MODEL=kt6 ;; *cava*) MODEL=kt5 ;; *barolo*) MODEL=ks ;; *pisco*) MODEL=ks2 ;;
            *imx7d-zelda*) case "$(cut -c4-6 /proc/usid 2>/dev/null)" in 11L|0WL|0WM|0WN|0WP|0WQ) _zs=ko3 ;; 0LM|0LN|0LP|0LQ|0P1|0P2|0P6|0P7|0P8|0S1|0S2|0S3|0S4|0S7|0SA) _zs=oa2 ;;
                *) if [ -e /sys/class/backlight/lm3697-bl0 ]; then _zs=ko3; elif [ -e /sys/class/backlight/max77796-bl ]; then _zs=oa2; elif [ -e /proc/self/ns/pid ]; then _zs=ko3; else _zs=oa2; fi ;; esac; MODEL=$_zs ;;
        esac
    fi
    if [ "$MODEL" = unknown ]; then
        case "$(printf '%s' "$_rp_u" | cut -c1-6)" in
            G000P1|G000S1|G000SA|G000S2) MODEL=oa2 ;; G000PP) MODEL=pw4 ;;
            G000WL|G000WM|G000WN|G000WP|G000WQ|G0011L) MODEL=ko3 ;;
            G090G1|G090LK|G090KB) MODEL=pw3 ;; G0910L) MODEL=kt4 ;; G0B0GC) MODEL=oa1 ;; G000K9) MODEL=kt3 ;;
            B01309) MODEL=kv ;; B05A22|901700) MODEL=pw2 ;; 90C606) MODEL=kt2 ;;
            G001PX|G001LG) MODEL=pw5 ;; G6G3KM) MODEL=kt6 ;;
        esac
    fi
fi
FW=$(cat /etc/prettyversion.txt 2>/dev/null || echo "unknown")
UNAME=$(uname -a 2>/dev/null || echo "unknown")
APK_COUNT=$(ls -1 "$APK_DIR"/*.apk 2>/dev/null | wc -l | tr -d ' ')
AVAIL_SPACE=$(df -h /mnt/base-us 2>/dev/null | awk 'NR==2{print $4}')
MEM_FREE=$(awk '
    /^MemTotal:/ { tot = $2 }
    /^MemAvailable:/ { avail = $2; has_avail = 1 }
    /^MemFree:/ { mf = $2 }
    /^Buffers:/ { buf = $2 }
    /^Cached:/ { cac = $2 }
    END {
        if (!has_avail) avail = mf + buf + cac
        printf "%dMB 可用 / %dMB 总计", int(avail/1024), int(tot/1024)
    }
' /proc/meminfo 2>/dev/null || free -m 2>/dev/null | awk '/Mem:/{print $4"MB / "$2"MB"}')

{
    echo "============================================================"
    echo "VeraDroid Mini 排障自检报告 / Diagnostic Report"
    echo "生成时间: $(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo unknown)"
    echo "============================================================"
    echo ""
    echo "[修复动作摘要]"
    echo "- 容器停止: $ACT_STOP"
    echo "- 锁清理:   $ACT_LOCKS"
    echo "- Swap:     $ACT_SWAP"
    echo "- 系统盘:   $ACT_UMOUNT"
    echo "- Direct-Boot: $ACT_DB (原失败次数: $FAIL_CNT, 已写入 boot-kindle-once)"
    echo "- APK 目录: $APK_DIR (已确保存在，发现 ${APK_COUNT:-0} 个 .apk)"
    echo ""
    echo "[设备与固件]"
    echo "Model:    $MODEL"
    echo "Firmware: $FW"
    echo "Kernel:   $UNAME"
    echo ""
    echo "[存储空间 df -h /mnt/base-us]"
    df -h /mnt/base-us 2>&1 || true
    echo ""
    echo "[内存状态 free -m]"
    free -m 2>&1 || true
    echo ""
    echo "[Swap 状态 /proc/swaps]"
    cat /proc/swaps 2>&1 || true
    echo ""
    echo "[VeraDroid Mini 文件与状态]"
    ls -lh "$SYSTEM_IMG" 2>&1 || echo "未找到 $SYSTEM_IMG"
    ls -la "$VD" 2>&1 || echo "未找到目录 $VD"
    echo "--- state ---"
    ls -la "$VD/state" 2>&1 || true
    echo "--- APKs ($APK_DIR) ---"
    ls -lh "$APK_DIR" 2>&1 || true
    echo ""
    echo "[veradroid.log 最后 40 行]"
    if [ -n "$LOG_TAIL" ]; then
        printf '%s\n' "$LOG_TAIL"
    else
        echo "(未在 $SYS/veradroid.log 读取到日志，可能系统盘当前未挂载或尚未启动过)"
    fi
    if [ -r "$VD/logs/install.log" ] && [ ! -f "$VD/build" ]; then
        echo ""
        echo "[veradroid-mini/logs/install.log 最后 20 行（未装成功时）]"
        tail -n 20 "$VD/logs/install.log" 2>&1 || true
        echo "/mnt/base-us 剩余: $(df -Pm /mnt/base-us 2>/dev/null | awk 'NR==2{print $4; exit}') MB（首次安装需 >= 1500 MB）"
    fi
    if [ -r "$VD/logs/start.log" ]; then
        echo ""
        echo "[veradroid-mini/logs/start.log 最后 20 行]"
        tail -n 20 "$VD/logs/start.log" 2>&1 || true
    fi
} > "$DIAG_FILE" 2>&1

sync 2>/dev/null || true

# 5. Best-effort cloud upload of diagnostic tarball if Wi-Fi is up
UPLOAD_LINE="云端上传: 未联网（已保存本地报告 veradroid-mini-diag.txt）"
if [ -n "$DIAG_STAGE" ] && [ -d "$DIAG_STAGE" ] && command -v curl >/dev/null 2>&1; then
    cp -f "$DIAG_FILE" "$DIAG_STAGE/veradroid-mini-diag.txt" 2>/dev/null || true
    dmesg 2>&1 | tail -n 500 > "$DIAG_STAGE/dmesg.txt" 2>/dev/null || true
    (ps -w 2>/dev/null || ps 2>/dev/null) > "$DIAG_STAGE/ps.txt" 2>/dev/null || true
    free -m > "$DIAG_STAGE/free.txt" 2>&1 || true
    cat /proc/swaps > "$DIAG_STAGE/swaps.txt" 2>&1 || true

    _up_model=$(cat "$DIAG_STAGE/.model" 2>/dev/null || echo "$MODEL")
    _up_model=$(printf 'mini-%s' "$_up_model" | tr -cd 'A-Za-z0-9_.-' | cut -c1-32)
    [ -n "$_up_model" ] || _up_model="mini-repair"

    # build（0.4.x）优先；version 文件一直是产品版本 0.1.0
    _up_ver=$(cat "$VD/build" 2>/dev/null || cat "$DIAG_STAGE/.version" 2>/dev/null || cat "$VD/version" 2>/dev/null || echo "0.1.0")
    _up_ver=$(printf '%s' "$_up_ver" | tr -cd 'A-Za-z0-9_.-' | cut -c1-32)
    [ -n "$_up_ver" ] || _up_ver="0.1.0"

    _up_did=$(cat "$DIAG_STAGE/.device-id" 2>/dev/null | tr -cd 'A-Za-z0-9._-' | cut -c1-40)
    if [ -z "$_up_did" ] && [ -r /proc/usid ]; then
        _up_did=$(cut -c1-16 /proc/usid 2>/dev/null | tr -cd 'A-Za-z0-9._-')
    fi
    _up_did=$(vd_diag_anon_id "$_up_did")
    [ -n "$_up_did" ] || _up_did="mini-repair"
    rm -f "$DIAG_STAGE/.device-id" "$DIAG_STAGE/.version" "$DIAG_STAGE/.model" 2>/dev/null || true

    _up_tgz="/tmp/mini-repair-diag-$$.tgz"
    if tar -czf "$_up_tgz" -C "$DIAG_STAGE" . 2>/dev/null && [ -s "$_up_tgz" ]; then
        _up_co=""
        _up_nc="$VD/network.conf"
        if [ -f "$_up_nc" ] && [ ! -L "$_up_nc" ]; then
            while IFS= read -r _l || [ -n "$_l" ]; do
                _l=$(printf '%s' "$_l" | tr -d '\r')
                case "$_l" in
                    VD_PROXY=*) _v=$(printf '%s' "${_l#VD_PROXY=}" | sed 's/^[" ]*//; s/[" ]*$//'); case "$_v" in ''|*[!A-Za-z0-9._:/@-]*) ;; *) _up_co="$_up_co -x $_v" ;; esac ;;
                    VD_IP=*)    _v=$(printf '%s' "${_l#VD_IP=}"    | sed 's/^[" ]*//; s/[" ]*$//'); case "$_v" in ''|*[!0-9.]*) ;; *) _up_co="$_up_co --resolve veradroid.wenjin.jp:443:$_v --resolve veradroid.wenjin.jp:80:$_v" ;; esac ;;
                    VD_DNS=*)   _v=$(printf '%s' "${_l#VD_DNS=}"   | sed 's/^[" ]*//; s/[" ]*$//'); case "$_v" in ''|*[!0-9.,]*) ;; *) _up_co="$_up_co --dns-servers $_v" ;; esac ;;
                esac
            done < "$_up_nc"
        fi
        _up_file=""
        _up_insec=""
        for _up_try in 1 2; do
            _up_rc=0
            _up_resp=$(curl $_up_co $_up_insec -sS --connect-timeout 8 --max-time 25 -H "Expect:" \
                -F "file=@$_up_tgz" \
                -F "model=$_up_model" \
                -F "version=$_up_ver" \
                -F "device_id=$_up_did" \
                "https://veradroid.wenjin.jp/api/diag/upload" 2>&1) || _up_rc=$?
            _up_file=$(printf '%s' "$_up_resp" | sed -n 's/.*"file" *: *"\([A-Za-z0-9._-]\{1,80\}\)".*/\1/p' | head -n 1)
            [ -n "$_up_file" ] && break
            if { [ "$_up_rc" = 60 ] || [ "$_up_rc" = 77 ]; } && [ -z "$_up_insec" ]; then
                _up_insec="-k"
                continue
            fi
            break
        done
        if [ -n "$_up_file" ]; then
            UPLOAD_LINE="云端诊断已上传，编号: #$_up_file"
            printf '\n[云端诊断上传]\nID: #%s\n' "$_up_file" >> "$DIAG_FILE" 2>/dev/null || true
            sync 2>/dev/null || true
        fi
    fi
    rm -f "$_up_tgz" 2>/dev/null || true
fi
[ -n "$DIAG_STAGE" ] && rm -rf "$DIAG_STAGE" 2>/dev/null || true

screen "VeraDroid Mini 排障自检已完成" \
    "----------------------------------------" \
    "容器与锁: 已安全停止并清理残留锁" \
    "系统盘/Swap: $ACT_UMOUNT" \
    "开机保护: $ACT_DB" \
    "机型/剩余空间: $MODEL | 可用 ${AVAIL_SPACE:-?}" \
    "内存(空/总): ${MEM_FREE:-?} | APK 数量: ${APK_COUNT:-0}" \
    "$UPLOAD_LINE" \
    "----------------------------------------" \
    "本地报告已保存: veradroid-mini-diag.txt" \
    "（10 秒后自动返回书架）"

sleep 10
exit 0
}
