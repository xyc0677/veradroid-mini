#!/bin/sh
# Name: VeraDroid Mini 卸载
# Author: ajie / wenjin.jp
# DontUseFBInk
#
# Standalone clean uninstaller for VeraDroid Mini.
# 100% isolated: NEVER touches full VeraDroid (/mnt/base-us/veradroid) or Kindle books.
# Requires two taps (10s - 120s apart) to prevent accidental uninstallation.
{
trap '' PIPE
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH

VD=/mnt/base-us/veradroid-mini
SYS=/mnt/base-us/system/veradroid-mini
SYSTEM_IMG=/mnt/base-us/veradroid-mini-sys.img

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
    if [ -n "$fb" ] && [ -n "$ft" ] && "$fb" -q -c -t regular="$ft",px=26,top=40,left=30,right=30 "$txt" >/dev/null 2>&1; then
        return 0
    fi
    r=1
    for l in "$@"; do
        eips 1 "$r" "$l" >/dev/null 2>&1 || true
        r=$((r + 2))
    done
}

if [ ! -d "$VD" ] && [ ! -f "$SYSTEM_IMG" ]; then
    screen "VeraDroid Mini 已经卸载了。" "VeraDroid Mini is already uninstalled."
    sleep 5
    exit 0
fi

CF="$VD/state/confirm"
mkdir -p "$VD/state" 2>/dev/null || true
bid=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo boot)
now=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
set -- $(cat "$CF" 2>/dev/null || true)
cw=${1:-}; cb=${2:-}; cu=${3:-0}
rm -f "$CF"

if ! { [ "$cw" = uninstall ] && [ "$cb" = "$bid" ] && [ $((now - cu)) -ge 10 ] && [ $((now - cu)) -le 120 ]; }; then
    echo "uninstall $bid $now" > "$CF" 2>/dev/null || true
    sync 2>/dev/null || true
    screen "要卸载 VeraDroid Mini 吗？ / Uninstall VeraDroid Mini?" "" \
        "卸载仅删除 VeraDroid Mini（不动 Kindle 书库，也不动完整版 VeraDroid）。" \
        "确定要卸载：等 10 秒，在 2 分钟内再点一次本入口。" \
        "To uninstall: wait 10s, then tap again within 2 minutes."
    sleep 10
    exit 0
fi

screen "正在卸载 VeraDroid Mini，请稍候..." "Uninstalling VeraDroid Mini..."

# Auto-disable Direct-Boot upstart job before deleting $VD so stock Kindle always boots cleanly
if [ -f "$VD/boot/direct-boot/disable-direct-boot.sh" ]; then
    sh "$VD/boot/direct-boot/disable-direct-boot.sh" >/dev/null 2>&1 || true
elif [ -f /etc/upstart/veradroid-mini-boot.conf ]; then
    (
        if command -v mntroot >/dev/null 2>&1; then
            mntroot rw >/dev/null 2>&1 && rm -f /etc/upstart/veradroid-mini-boot.conf; mntroot ro >/dev/null 2>&1 || true
        else
            mount -o remount,rw / >/dev/null 2>&1 && rm -f /etc/upstart/veradroid-mini-boot.conf; mount -o remount,ro / >/dev/null 2>&1 || true
        fi
    ) || true
fi
rm -f "$VD/state/direct-boot.on" "$VD/state/boot-fail-count" "$VD/state/boot-kindle-once" /dev/shm/veradroid-mini/direct-boot.active 2>/dev/null || true

if [ -f "$VD/boot/uninstall.sh" ]; then
    cp "$VD/boot/uninstall.sh" /tmp/veradroid-mini-uninstall.sh 2>/dev/null || true
    cd / && VD_PURGE=1 sh /tmp/veradroid-mini-uninstall.sh </dev/null >/dev/null 2>&1 || true
    UN_SAID=1      # 结果它自己写在屏上，停一会儿就回 Kindle 主页；这里再画一遍会又盖成一页白
    rm -f /tmp/veradroid-mini-uninstall.sh
else
    swapoff "$SYS/vdswap.img" 2>/dev/null || true
    grep -q " $SYS " /proc/mounts 2>/dev/null && { umount "$SYS" 2>/dev/null || umount -l "$SYS" 2>/dev/null || true; }
    for b in /sys/block/loop*/loop/backing_file; do
        case "$(cat "$b" 2>/dev/null || true)" in
            *veradroid-mini-sys.img)
                l=${b%/loop/backing_file}; l=${l##*/}; n=${l#loop}
                losetup -d "/dev/loop$n" 2>/dev/null || losetup -d "/dev/loop/$n" 2>/dev/null || true
                ;;
        esac
    done
    rm -f "$SYSTEM_IMG"
    rm -rf "$SYS" "$VD" /dev/shm/veradroid-mini
fi

for d in /mnt/us/documents /mnt/base-us/documents; do
    for f in "$d/VeraDroid Mini 启动.sh" "$d/VeraDroid Mini 安装.sh" "$d/VeraDroid-Mini.sh" "$d/VeraDroid-Mini-Update.sh" "$d/VeraDroid-Mini-Uninstall.sh" "$d/VeraDroid-Mini-Install.sh"; do
        [ -f "$f" ] && rm -f "$f" 2>/dev/null || true
        [ -d "$f.sdr" ] && rm -rf "$f.sdr" 2>/dev/null || true
        [ -d "${f%.sh}.sdr" ] && rm -rf "${f%.sh}.sdr" 2>/dev/null || true
    done
    # Remove single-app WeRead shortcut ONLY if it belongs to VeraDroid Mini (never touch full VeraDroid)
    if [ -f "$d/VeraDroid-WeRead.sh" ] && grep -q '/mnt/base-us/veradroid-mini/' "$d/VeraDroid-WeRead.sh" 2>/dev/null; then
        rm -f "$d/VeraDroid-WeRead.sh" 2>/dev/null || true
        rm -rf "$d/VeraDroid-WeRead.sh.sdr" "$d/VeraDroid-WeRead.sdr" 2>/dev/null || true
    fi
done

sync 2>/dev/null || true
# 只让书库重看我们自己的入口，不整库重扫：整库重扫会重建条目，书会从收藏夹里掉出来（12-11 KPW3 用户装完 Mini 有 130 本，#851）
for _rs in "VeraDroid-Mini.sh" "VeraDroid-Mini-Update.sh" "VeraDroid-Mini-Install.sh" "VeraDroid-Mini-Uninstall.sh" "VeraDroid Mini 启动.sh" "VeraDroid Mini 安装.sh" "VeraDroid-WeRead.sh"; do
    lipc-set-prop com.lab126.scanner reScanFile "/mnt/us/documents/$_rs" >/dev/null 2>&1 || true
done
[ -n "${UN_SAID:-}" ] || { screen "VeraDroid Mini 已卸载完成。" "VeraDroid Mini uninstalled."; sleep 5; }
exit 0
}
