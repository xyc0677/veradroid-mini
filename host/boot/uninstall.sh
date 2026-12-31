#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# 卸载 VeraDroid（cmd.sh 的 uninstall 先把本脚本拷到 /tmp 再运行，因为它会删掉 $VD）。
# 保留：Android 里的书 / 微信读书下载 / 账号 token（data/media）、Kindle 自己的一切。
# 2026-11-10 修正（eink-emulator 复现）：旧版先跑 stop.sh（会卸载 loop 系统盘），再去 mv data/media，
# 这时已经找不到了，接着删掉 veradroid-sys.img —— PW5 / KT5 / KT6 上 Android 里的书全没了。
{
VD=/mnt/base-us/veradroid-mini
. $VD/boot/lib/common.sh
ULOG=/mnt/base-us/veradroid-mini/logs/uninstall.log
mkdir -p /mnt/base-us/veradroid-mini/logs 2>/dev/null
# VD_PURGE=1（书库入口“VeraDroid 卸载”，只给只在模拟器上验证过的机型建）：不留任何痕迹——Android 里的数据也删，
# 安装器的日志 / 清单 / 备份也删（备份只在核对过 Kindle 书库一个文件都没少之后才删）。日志写 /tmp（重启就没了）。
PURGE=${VD_PURGE:-0}
[ "$PURGE" = 1 ] && ULOG=/tmp/veradroid-mini-uninstall.log
exec >>$ULOG 2>&1
echo "== $(date) uninstall"
# 残留空间回收（boot/lib/reclaim.sh）：先读进内存，下面会删掉 $VD
[ -f "$VD/boot/lib/reclaim.sh" ] && . "$VD/boot/lib/reclaim.sh"
[ -f "$VD/boot/lib/framework.sh" ] && . "$VD/boot/lib/framework.sh"      # 卸完以后回 Kindle 主页用（kindle_home）
UN_F0=; type vdr_free_kb >/dev/null 2>&1 && UN_F0=$(vdr_free_kb)
UN_FB=; UN_FB_TMP=; UN_TOOLS_TMP=
for _c in "$FBINK" "$(command -v fbink 2>/dev/null)" /var/local/kmc/bin/fbink /mnt/us/libkh/bin/fbink /mnt/us/koreader/fbink /mnt/base-us/veradroid-mini/bin/fbink; do
    [ -n "$_c" ] && [ -x "$_c" ] && "$_c" -e >/dev/null 2>&1 && { UN_FB=$_c; break; }
done
case "$UN_FB" in "$VD"/*|/mnt/base-us/veradroid-mini/*)
    if cp "$UN_FB" /tmp/vd-uninstall-fbink 2>/dev/null && chmod +x /tmp/vd-uninstall-fbink 2>/dev/null; then
        UN_FB=/tmp/vd-uninstall-fbink; UN_FB_TMP=$UN_FB
    fi ;;
esac
trap '[ -n "$UN_FB_TMP" ] && rm -f "$UN_FB_TMP"; [ -n "$UN_TOOLS_TMP" ] && rm -rf "$UN_TOOLS_TMP"' EXIT
UN_FONT=
for _f in /usr/java/lib/fonts/STHeitiMedium.ttf /usr/java/lib/fonts/STSongMedium.ttf /usr/java/lib/fonts/MYingHeiSMedium.ttf; do
    [ -f "$_f" ] && { UN_FONT=$_f; break; }
done
# say <中文> [纯ASCII英文回退] [eips行号]：优先用 fbink 显示中文，回退 eips 时仅输出 ASCII 英文（eips 不支持中文）
say() {
    _zh=$1; _en=${2:-VeraDroid uninstall (see logs/uninstall.log)}; _row=${3:-4}
    t "uninstall: $_zh"
    if [ -n "$UN_FB" ] && [ -x "$UN_FB" ] && [ -n "$UN_FONT" ]; then
        _sw=$("$UN_FB" -e 2>/dev/null | tr ';' '\n' | sed -n 's/^viewWidth=//p' | head -1)
        case "$_sw" in ''|*[!0-9]*) _sw=1272 ;; esac
        _px=$((38 * _sw / 1272)); [ "$_px" -ge 22 ] || _px=22      # 以前是 26，挤在最上面两行，整屏看着像白屏
        if _fe=$("$UN_FB" -q -c -m -M -t regular="$UN_FONT",px=$_px,left=$((60 * _sw / 1272)),right=$((60 * _sw / 1272)) "$_zh" 2>&1 >/dev/null); then
            case "$_fe" in
                *Unidentified*|*SEND_UPDATE*|*rror*|*ailed*) ;;
                *) return 0 ;;
            esac
        fi
    fi
    if command -v eips >/dev/null 2>&1; then
        eips -c >/dev/null 2>&1 || true
        eips 1 "$_row" "$_en" >/dev/null 2>&1 || true
    fi
}
# 结果停 12 秒，再让 Kindle 回到主页重画。以前最后一句话画上去就结束了：Kindle 界面其实早就好了，但没人叫它重画，
# 屏幕一直停在几乎全白的一页，看着像卡死（12-28 用户“全部删除后白屏 5 分钟”，PW5 模拟器复现）。
# VD_UN_HOME=0：调用方自己接着画（Mini 管理器）。kindle_home 来自 framework.sh，开头读进了内存，$VD 删了也能用
un_home() {
    [ "${VD_UN_HOME:-1}" != 0 ] || return 0
    sleep "${VD_UN_STAY:-12}"
    type kindle_home >/dev/null 2>&1 && NOFW= kindle_home >/dev/null 2>&1
    return 0
}
# 2026-11-29（用户报告：卸载后分区空间没放出来，重装又占 2 GB）：
#  - 系统盘镜像还挂在 loop 设备上时 rm 只是让文件“看不见”，空间要等 loop 放手才还给分区，而且重装时 img_loops 看不到它。
#    所以删镜像之前一定要确认没有 loop 抓着（摘 → 结束占着的进程 → 再摘）；摘不掉就不删：镜像留着（书已经拷出来了），说清楚原因，重启后再清。
#  - 结束时把 Kindle 可用空间的前后变化写进日志和屏幕。
un_attached() { type img_loops >/dev/null 2>&1 && img_loops; return 0; }
un_img_detach() {
    type img_loops >/dev/null 2>&1 || return 0
    un_i=0
    while [ -n "$(img_loops)" ] && [ $un_i -lt 6 ]; do
        for un_l in $(img_loops); do losetup -d "$(loop_dev $un_l)" 2>/dev/null || true; done
        [ -z "$(img_loops)" ] && break
        [ $un_i = 1 ] && type img_release >/dev/null 2>&1 && img_release $(img_loops)
        un_i=$((un_i + 1)); sleep 1
    done
    return 0
}
UN_PIN=0; UN_SP=; UN_SPEN=
un_space() {
    type vdr_free_kb >/dev/null 2>&1 && [ -n "$UN_F0" ] || return 0
    sync 2>/dev/null || true
    un_f1=$(vdr_free_kb)
    UN_SP="（Kindle 可用空间 $((UN_F0 / 1024)) → $((un_f1 / 1024)) MB）"
    UN_SPEN=" Free: $((UN_F0 / 1024)) -> $((un_f1 / 1024)) MB."
    t "uninstall: free space on the Kindle partition $((UN_F0 / 1024)) MB -> $((un_f1 / 1024)) MB"
}
# 卸载停止时：本次从 loop 系统盘拷出来的书（KEEP）只是副本，原件还在镜像里 → 删掉副本，否则下次重试会因为 KEEP 已存在而永远停住
MADEKEEP=0
fail() { if [ "$MADEKEEP" = 1 ] && [ -d "$SYS/data/media" ] && [ -d "$KEEP" ]; then rm -rf /mnt/base-us/veradroid-mini/backup/media-keep; t "uninstall: 已删掉本次的书副本 $KEEP（原件仍在系统盘里）"; fi; if [ -n "$KEEPPREV" ] && [ -d "$KEEPPREV" ] && [ ! -e "$KEEP" ]; then mv "$KEEPPREV" "$KEEP" 2>/dev/null && t "uninstall: 已把 $KEEPPREV 放回 $KEEP"; fi; say "卸载停止：$1（什么都没删）" "Uninstall stopped: ${2:-see uninstall.log} (nothing deleted)" 5; un_home; exit 1; }
KEEP=/mnt/base-us/veradroid-mini/backup/media-keep
# 上一次卸载留下的书（backup/media-keep，或老版本放在根目录的 veradroid-media-keep）还在：以前这里直接“卸载停止”，
# 用户就再也卸不掉了（重新安装后系统盘里已经有 data/media，安装器不会再去动 media-keep）。现在改名留着（绝不删），本次照常卸载；
# 改名后的 media-keep.prev-<时间> 只有用户自己会删。本次停下来时 fail() 把改名的那份放回原位。
# BEGIN vd_keep_aside
KEEPPREV=; ROOTKEEP=/mnt/base-us/veradroid-mini-media-keep   # root-legacy
vd_keep_aside() {
    ka_ts=$(date +%Y%m%d-%H%M%S 2>/dev/null || echo $$)
    if [ -e "$KEEP" ]; then
        ka_d="$KEEP.prev-$ka_ts"; [ -e "$ka_d" ] && ka_d="$ka_d.$$"
        if mv "$KEEP" "$ka_d" 2>/dev/null; then KEEPPREV=$ka_d; t "uninstall: 上一次卸载留下的书 $KEEP 改名为 $ka_d（保留，不删）"
        else fail "$KEEP 已存在而且改不了名" "media-keep exists and cannot be set aside"; fi
    fi
    if [ -e "$ROOTKEEP" ]; then   # root-legacy
        mkdir -p "${KEEP%/*}" 2>/dev/null
        ka_d="$KEEP.prev-$ka_ts-root"; [ -e "$ka_d" ] && ka_d="$ka_d.$$"
        if mv "$ROOTKEEP" "$ka_d" 2>/dev/null; then t "uninstall: 根目录里的 $ROOTKEEP 改名为 $ka_d（保留，不删）"
        else fail "$ROOTKEEP 已存在而且改不了名" "veradroid-media-keep exists and cannot be set aside"; fi   # root-legacy
    fi
    return 0
}
# END vd_keep_aside
if [ "$PURGE" = 1 ]; then UN_WHAT='微信读书的书、账号和设置一起删除'; UN_WHATEN='removing all WeRead data too'
else UN_WHAT='微信读书的书和账号会留着'; UN_WHATEN='books and account are kept'; fi
un_busy() { say "正在卸载 VeraDroid Mini（$UN_WHAT）

要一两分钟，中途会闪出 Kindle 主页，请等到提示卸载完成" "Uninstalling VeraDroid Mini ($UN_WHATEN), 1-2 minutes..." 4; }
sleep 1
cd /                                   # 自己的工作目录也不能在 $SYS 里
# 2026-11-12（kt6-517104 模拟器复现）：卸载以前不管自动更新。auto-update.sh 跑的是 /dev/shm 里的副本，卸载后还活着；
# 它看到“Android 没在运行 + 服务器有新版”就下载整包重装——卸载进行到一半时它已经在往同一个系统盘里装（结果是一套开不了机的系统，
# 之后点安装只得到“另一个安装/更新正在进行”），卸载完成以后它也会在下一次检查时把刚卸掉的 VeraDroid 又装回来。
# 所以：先停自动更新，再停正在跑的安装器（连同它的 curl / tar），清掉它们的锁和临时目录，然后才开始卸载。
# The pid files live on the user partition and survive a reboot: the pid may now belong to any process (a Kindle daemon),
# so only kill what is still an installer / auto-updater.
vd_pid() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null && tr '\0' ' ' < /proc/$1/cmdline 2>/dev/null | grep -q -e bootstrap -e auto-update -e VeraDroid -e veradroid; }
# 自己和自己的祖先不杀：从面板 / 设置卸载时，本脚本是命令监听（veradroid.sh 的子 shell）起的，
# BusyBox 的 pgrep -P 不排除祖先，递归会走到监听进程和本脚本自己，`kill $$` 把卸载自己停掉（2026-12-17 审查）
UN_ANC=" "; _ua=$$
while [ -n "$_ua" ] && [ "$_ua" -gt 1 ] 2>/dev/null; do
    UN_ANC="$UN_ANC$_ua "
    _ua=$(sed 's/.*) //' /proc/$_ua/stat 2>/dev/null | awk '{print $2}')
done
kill_tree() {
    for c in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$c"; done
    case "$UN_ANC" in *" $1 "*) return 0 ;; esac
    kill "$1" 2>/dev/null
}
# 停 Android 之前就说：以前要等 Kindle 界面整个恢复（约一分钟）才有第一句提示。先停看门狗和显示桥，不然 Android 的画面马上又盖上来
# （只写 ctl/sleep 不行，看门狗当成残留几秒就清掉，PW5 模拟器实测）
for _uf in guard watchdog epd; do
    _up=$(cat "$W/$_uf.pid" 2>/dev/null); case "$_up" in ''|*[!0-9]*) continue ;; esac
    case "$UN_ANC" in *" $_up "*) ;; *) kill "$_up" 2>/dev/null ;; esac
done
un_busy
ap=$(cat $W/autoupdate.pid 2>/dev/null); [ -n "$ap" ] || ap=$(cat /mnt/base-us/veradroid-mini/state/autoupdate.lock/pid 2>/dev/null); [ -n "$ap" ] || ap=$(cat /mnt/base-us/veradroid-mini-autoupdate.lock/pid 2>/dev/null)   # root-legacy: 更新前起的老自动更新
if [ "$ap" != "$$" ] && vd_pid "$ap"; then kill_tree "$ap"; t "uninstall: 已停止自动更新（pid $ap）"; fi
ip=$(cat /mnt/base-us/veradroid-mini/state/install.lock/pid 2>/dev/null); vd_pid "$ip" || ip=$(cat /mnt/base-us/veradroid-mini-install.lock/pid 2>/dev/null)   # root-legacy: 老版本的安装器
if [ "$ip" != "$$" ] && vd_pid "$ip"; then
    kill_tree "$ip"; t "uninstall: 已停止正在运行的安装器（pid $ip）"
    i=0; while [ $i -lt 10 ] && kill -0 "$ip" 2>/dev/null; do sleep 1; i=$((i + 1)); done
    kill -9 "$ip" 2>/dev/null
fi
rm -rf /mnt/base-us/veradroid-mini/state/autoupdate.lock /mnt/base-us/veradroid-mini/state/install.lock 2>/dev/null
rm -f $W/autoupdate.pid /mnt/base-us/veradroid-mini/state/autoupdate-bootstrap.sh /mnt/base-us/veradroid-mini/state/autoupdate-bootstrap.sh.part 2>/dev/null
rm -rf /mnt/base-us/veradroid-mini-autoupdate.lock /mnt/base-us/veradroid-mini-install.lock /mnt/base-us/veradroid-mini-autoupdate-bootstrap.sh /mnt/base-us/veradroid-mini-autoupdate-bootstrap.sh.part 2>/dev/null   # root-legacy
# 删程序时 logs / backup 留着（卸载日志、安装前备份、卸载时拷出来的书），state 里只留书库清单这类以后还有用的记录：
# 锁、半截安装标记、安装器临时目录、系统盘调整记录删掉。以前这些都在根目录，那边的老文件一起删。
un_clean() {
    # 放在 Kindle 空间里的书和媒体（VeraDroid-Media，用户自己开的）在程序目录之外，卸载一个字节都不动
    [ -d /mnt/base-us/VeraDroid-Media ] && t "uninstall: /mnt/base-us/VeraDroid-Media 里的书和媒体文件原样保留（不删）"
    # 用户自己放的字体（veradroid/fonts = Android 的 内部存储/Fonts）和屏保图片不删：挪进 backup/user-files，重新安装时放回去
    if type vd_user_keep >/dev/null 2>&1; then t "uninstall: 用户的字体 / 屏保留在 veradroid/backup/user-files：$(vd_user_keep "$VD") 个文件"; fi
    vd_prog_rm "$VD"
    rm -rf "$VD_STATE"/install.lock "$VD_STATE"/autoupdate.lock "$VD_STATE"/install.[0-9]* 2>/dev/null
    rm -f "$VD_STATE"/install.incomplete "$VD_STATE"/autoupdate-bootstrap.sh "$VD_STATE"/autoupdate-bootstrap.sh.part "$VD_STATE"/resize.state "$VD_STATE"/resize.pending "$VD_STATE"/resize.last "$VD_STATE"/resize.notify "$VD_LOGS"/resize.log 2>/dev/null
    rm -rf /mnt/base-us/veradroid-mini-install.[0-9]* 2>/dev/null   # root-legacy
    rm -f /mnt/base-us/veradroid-mini-install.incomplete /mnt/base-us/veradroid-mini-resize.state /mnt/base-us/veradroid-mini-resize.pending /mnt/base-us/veradroid-mini-resize.last /mnt/base-us/veradroid-mini-resize.notify /mnt/base-us/veradroid-mini-resize.log 2>/dev/null   # root-legacy
    return 0
}
# 2026-11-13（Oasis 2 模拟器，发布门）：点卸载时一次启动还在半路（veradroid.sh 停在开机前的准备里），卸载的 stop.sh 先跑完，
# 那次启动随后照样起了容器、又拉起自动更新，系统盘一直挂着，卸载半途而废。先把正在启动的脚本（连同子进程）停掉，再 stop.sh。
for sp in $(ps 2>/dev/null | grep -E '[v]eradroid-mini/boot/veradroid\.sh|[V]eraDroid-Mini\.sh|[V]eraDroid Mini 启动\.sh' | awk '{print $1}'); do
    [ "$sp" != "$$" ] && kill -0 "$sp" 2>/dev/null && { kill_tree "$sp"; t "uninstall: 已停止正在进行的启动（pid $sp）"; }
done
# Auto-remove Direct-Boot upstart job if installed
if [ -f "$VD/boot/direct-boot/disable-direct-boot.sh" ]; then
    sh "$VD/boot/direct-boot/disable-direct-boot.sh" >/dev/null 2>&1 || true
elif [ -f /etc/upstart/veradroid-mini-boot.conf ]; then
    if command -v mntroot >/dev/null 2>&1; then
        mntroot rw >/dev/null 2>&1 && rm -f /etc/upstart/veradroid-mini-boot.conf; mntroot ro >/dev/null 2>&1 || true
    else
        mount -o remount,rw / >/dev/null 2>&1 && rm -f /etc/upstart/veradroid-mini-boot.conf; mount -o remount,ro / >/dev/null 2>&1 || true
    fi
fi
rm -f "$VD/state/direct-boot.on" "$VD/state/boot-fail-count" "$VD/state/boot-kindle-once" /dev/shm/veradroid-mini/direct-boot.active 2>/dev/null || true
sh $VD/boot/stop.sh >/dev/null 2>&1
# Wi-Fi 一定要还给 Kindle：卸载以后就没有东西能修它了（完整版 #736：锁屏关 Wi-Fi 时强制重启，关闭状态留在 Kindle 里）
[ "$(wifi_dis wifi 2>/dev/null)" = 1 ] && wifi_restore_iface 2>/dev/null
wifi_wifid_heal 2>/dev/null || true
for _sw in "$SYS/vdswap.img" /mnt/base-us/veradroid-mini-swap /mnt/base-us/veradroid-mini-swap.img /mnt/base-us/vdswap.img; do
    swapoff "$_sw" 2>/dev/null || true
done
for _sw in /mnt/base-us/veradroid-mini-swap /mnt/base-us/veradroid-mini-swap.img /mnt/base-us/vdswap.img; do
    grep -qF "$_sw" /proc/swaps 2>/dev/null || rm -f "$_sw" 2>/dev/null
done
# 2026-11-10（pw5-5182 模拟器复现）：开机途中的 veradroid.sh 还开着 $SYS/veradroid.log（exec >>$LOG），
# stop.sh 不杀它 → 系统盘卸不掉 → “卸载停止：还挂着”。卸载前先关掉所有还打开 $SYS 的进程（不含自己）。
sys_holders() {
    for p in /proc/[0-9]*; do
        pid=${p#/proc/}; [ "$pid" = "$$" ] && continue
        ls -l $p/cwd $p/root $p/fd 2>/dev/null | grep -qE -- "-> $SYS(/|\$)" && echo "$pid"
    done
}
i=0
while [ $i -lt 6 ]; do
    h=$(sys_holders); [ -z "$h" ] && break
    t "uninstall: 关掉仍占用 $SYS 的进程: $(for x in $h; do printf '%s(%s) ' $x "$(tr '\0' ' ' < /proc/$x/cmdline 2>/dev/null | cut -c1-60)"; done)"
    if [ $i -lt 4 ]; then kill $h 2>/dev/null; else kill -9 $h 2>/dev/null; fi
    sleep 1; i=$((i + 1))
done
un_busy
vd_keep_aside
LOOPIMG=0
if [ -f "$SYSTEM_IMG" ]; then
    LOOPIMG=1
    storage_mount || fail "系统盘挂不上" "cannot mount system image"
    grep -q " $SYS " /proc/mounts || fail "系统盘没有挂上" "system image not mounted"
fi
mounts_under "$SYS/rootfs" 1 && fail "$SYS/rootfs 下面还有挂载" "rootfs still has mounts"
LOWSPACE_KEEP_IMG=0
if [ "$PURGE" != 1 ] && [ -d "$SYS/data/media" ]; then
    mkdir -p "${KEEP%/*}" 2>/dev/null
    if [ "$LOOPIMG" = 1 ]; then
        # 清掉无用户数据的临时文件与指向容器根的符号链接（vfat 不支持符号链接，cp -a 会失败导致老机型卸载不了）
        rm -rf "$SYS/data/media/0/.upload" 2>/dev/null
        for _kl in "$SYS/data/media/0/KindleLibrary" "$SYS/data/media/0/KindleFonts" "$SYS/data/media/0/Fonts"; do
            [ -L "$_kl" ] && rm -f "$_kl" 2>/dev/null
        done
        # 系统盘里的 data/media 和 /mnt/base-us 不是同一个文件系统：先完整拷出来，核对，再删镜像
        n1=$(find "$SYS/data/media" -type f 2>/dev/null | wc -l | tr -d ' ')
        if [ "${n1:-0}" -gt 0 ]; then
            need=$(du -sk "$SYS/data/media" 2>/dev/null | awk '{print $1}')
            free=$(df -k /mnt/base-us | awk 'NR==2{print $4}')
            if [ $(( ${need:-0} + 16384 )) -gt "${free:-0}" ] && ! mounts_under "$VD" 1; then
                # 先把 e2fsck / resize2fs 拷到 /tmp，避免删掉 $VD/bin 后低空间保镜像时 vdr_shrink_img 找不到工具
                if mkdir -p /tmp/vd-uninstall-tools 2>/dev/null; then
                    UN_TOOLS_TMP=/tmp/vd-uninstall-tools
                    for _ut in e2fsck resize2fs; do
                        if [ -x "$VD/bin/$_ut" ]; then
                            cp "$VD/bin/$_ut" "$UN_TOOLS_TMP/$_ut" 2>/dev/null && chmod +x "$UN_TOOLS_TMP/$_ut" 2>/dev/null
                        fi
                    done
                    PATH="$UN_TOOLS_TMP:$PATH"; export PATH
                fi
                # 先清掉 $VD 里的程序/缓存文件腾出 /mnt/base-us 空间，避免 4G 老机型误触发保留 1.7G 镜像
                rm -rf "$VD/bin" "$VD/apps" "$VD/webview-alt" "$VD/update" 2>/dev/null
                sync 2>/dev/null || true
                free=$(df -k /mnt/base-us | awk 'NR==2{print $4}')
            fi
            if [ $(( ${need:-0} + 16384 )) -gt "${free:-0}" ]; then
                # 空间不够拷：只删系统部分，镜像（里面有书）留下；继续走完后续清理（恢复 KEEPPREV、删书库入口与 KUAL 菜单）
                rm -rf "$SYS/rootfs" "$SYS/data/dalvik-cache" "$SYS/vdswap.img" 2>/dev/null
                LOWSPACE_KEEP_IMG=1
            else
                rm -rf "$KEEP.partial" 2>/dev/null
                # vfat 用户存储（KT5、PW5、KPW3/KV/KPW4 等）不能 chown 也不支持 symlink：忽略这两类告警，按普通文件数量核对
                if ! cp -a "$SYS/data/media" "$KEEP.partial" 2>/tmp/vd-uninstall-cp.err; then
                    if grep -v -E 'preserve ownership|can'\''t create symlink|symbolic link|Operation not permitted' /tmp/vd-uninstall-cp.err | grep -q .; then rm -rf "$KEEP.partial"; fail "拷贝书失败" "failed to copy books"; fi
                    t "uninstall: 用户存储不支持属主/符号链接（vfat），普通文件已拷完"
                fi
                rm -f /tmp/vd-uninstall-cp.err
                n2=$(find "$KEEP.partial" -type f 2>/dev/null | wc -l | tr -d ' ')
                [ "$n1" = "$n2" ] || { rm -rf "$KEEP.partial"; fail "拷贝核对失败 ($n1/$n2)" "copy verify mismatch ($n1/$n2)"; }
                mv "$KEEP.partial" "$KEEP" || fail "无法保存书" "failed to move books"
                MADEKEEP=1
            fi
        fi
    else
        mv "$SYS/data/media" "$KEEP" || fail "无法保存书" "failed to move books"
    fi
fi
# 这次没有新的书要留（系统盘里没有 data/media，或低空间留在镜像里）：把改名留下的那份放回 media-keep，重新安装时照旧由安装器搬回系统盘
[ -n "$KEEPPREV" ] && [ -d "$KEEPPREV" ] && [ ! -e "$KEEP" ] && mv "$KEEPPREV" "$KEEP" 2>/dev/null && KEEPPREV=
# 一次关不掉就确认 Android 停了再关（#448/#450）
swapoff "$SYS/vdswap.img" 2>/dev/null || sys_swap_off_sure || true
storage_umount
if mounts_under "$SYS" 1; then
    h=$(sys_holders)
    [ -n "$h" ] && { kill -9 $h 2>/dev/null; sleep 1; }
    storage_umount
    mounts_under "$SYS" 1 && { umount -l "$SYS" 2>/dev/null || true; usleep 200000 2>/dev/null || sleep 1; }
fi
# 延迟卸载以后还开着的交换文件只剩相对路径：重挂同一个 loop 关掉它，否则 loop 摘不掉、删掉的镜像占的空间要到重启才还
vd_swap_orphan_off "${SYSTEM_IMG##*/}" t || true
for _ul in $(img_loops 2>/dev/null); do
    losetup -d "$(loop_dev "$_ul")" 2>/dev/null || true
done
mounts_under "$SYS/rootfs" 1 && fail "$SYS/rootfs 下面还有挂载" "rootfs still has mounts"
mounts_under "$VD" 1 && fail "$VD 下面有挂载" "veradroid still has mounts"
LOWSPACE_SHRUNK=0
# 空间不够拷书、镜像连书一起留下：用前面拷到 /tmp 的（或系统自带的）e2fsck / resize2fs 把镜像缩到刚好放得下里面的东西（不是 2 GB 一直占着）
if [ "$LOWSPACE_KEEP_IMG" = 1 ] && type vdr_shrink_img >/dev/null 2>&1; then
    un_img_detach
    if [ -z "$(un_attached)" ]; then
        if vdr_shrink_img; then LOWSPACE_SHRUNK=1; else t "uninstall: 系统盘镜像没能缩小，原样留着"; fi
    else
        t "uninstall: 系统盘镜像还被 loop 抓着，不缩小"
    fi
fi
[ -n "$UN_TOOLS_TMP" ] && rm -rf "$UN_TOOLS_TMP"
un_clean
if [ "$LOOPIMG" = 1 ] && [ "$LOWSPACE_KEEP_IMG" != 1 ]; then
    un_img_detach
    if [ -n "$(un_attached)" ]; then
        UN_PIN=1
        t "uninstall: 系统盘镜像 $SYSTEM_IMG 还被 loop 抓着（$(un_attached | tr '\n' ' ')），没有删它：现在删只会让空间留在内存里放不出来；重启 Kindle 后再清理残留空间"
    else
        rm -f "$SYSTEM_IMG" /mnt/base-us/veradroid-mini-sys.img.* 2>/dev/null
        sync 2>/dev/null || true
    fi
fi
if mounts_under "$SYS" 1; then
    UN_PIN=1
    t "uninstall: $SYS 下面还有挂载，没有删（不能穿过挂载删）；重启 Kindle 后再清理残留空间"
else
    rm -rf "$SYS" 2>/dev/null
fi
for _sw in /mnt/base-us/veradroid-mini-swap /mnt/base-us/veradroid-mini-swap.img /mnt/base-us/vdswap.img; do
    swapoff "$_sw" 2>/dev/null || true
    grep -qF "$_sw" /proc/swaps 2>/dev/null || rm -f "$_sw" 2>/dev/null
done
rm -rf /mnt/base-us/veradroid-mini.bak.* 2>/dev/null       # 很早的版本留下的程序目录备份（没有用户数据）  root-legacy
# $SYS.pre-ext4.* 可能是 loop 系统盘之前的书，不删（重新安装时会搬回去）
if [ "$LOOPIMG" = 1 ]; then
    # KT5 / KT6 等：/mnt/base-us/system 是 fscrypt 加密目录，不加密的目录 mv 不进去（EPERM，模拟器实测）。
    # 书就留在 veradroid/backup/media-keep，重新安装时 bootstrap 会把它搬进新的系统盘。
    :
elif [ "$PURGE" != 1 ]; then
    mkdir -p "$SYS/data"
    [ -d "$KEEP" ] && mv "$KEEP" "$SYS/data/media"
fi
rm -f /mnt/base-us/veradroid-mini-version /mnt/base-us/veradroid-mini-model /mnt/base-us/veradroid-mini-device-id /mnt/base-us/veradroid-mini-fullupdate.log /mnt/base-us/veradroid-mini-fullupdate.rc   # root-legacy: 很早的版本放在根目录的元数据
# 书库里我们自己建的启动入口和 KUAL 菜单也拿掉：程序没了以后入口还留着，点了只会说“未安装”（用户报告：只剩一个入口而且打不开）。
# 只按固定名字删我们自己建的东西；KUAL 目录要确认里面是我们那几份文件才删。别的 .sh 入口、别的扩展一律不动。
for uL in "/mnt/us/documents/VeraDroid Mini 启动.sh" "/mnt/base-us/documents/VeraDroid Mini 启动.sh" "/mnt/us/documents/VeraDroid-Mini.sh" "/mnt/base-us/documents/VeraDroid-Mini.sh" "/mnt/us/documents/VeraDroid-WeRead.sh" "/mnt/base-us/documents/VeraDroid-WeRead.sh"; do
    if [ -f "$uL" ] && grep -q '/mnt/base-us/veradroid-mini/boot/veradroid.sh' "$uL" 2>/dev/null; then
        rm -f "$uL"; [ -d "$uL.sdr" ] && [ ! -L "$uL.sdr" ] && rm -rf "$uL.sdr"
        [ -d "${uL%.sh}.sdr" ] && [ ! -L "${uL%.sh}.sdr" ] && rm -rf "${uL%.sh}.sdr"
        t "uninstall: 已删除书库入口 $uL"
    fi
done
for uL in /mnt/us/documents/VeraDroid-Mini-Update.sh /mnt/base-us/documents/VeraDroid-Mini-Update.sh; do
    [ -f "$uL" ] && grep -q '/mnt/base-us/veradroid-mini' "$uL" 2>/dev/null || continue
    rm -f "$uL"
    for uD in "$uL.sdr" "${uL%.sh}.sdr"; do [ -d "$uD" ] && [ ! -L "$uD" ] && rm -rf "$uD"; done
    t "uninstall: 已删除书库入口 $uL"
done
# BEGIN vd_retire_uninstall_entry
vd_retire_uninstall_entry() {
    for d in /mnt/us/documents /mnt/base-us/documents; do
        f=$d/VeraDroid-Mini-Uninstall.sh
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        grep -q '^VD=/mnt/base-us/veradroid-mini$' "$f" 2>/dev/null || continue
        rm -f "$f" 2>/dev/null || continue
        for s in "$d/VeraDroid-Mini-Uninstall.sh.sdr" "$d/VeraDroid-Mini-Uninstall.sdr"; do [ -d "$s" ] && [ ! -L "$s" ] && rm -rf "$s" 2>/dev/null; done
        command -v vlog >/dev/null 2>&1 && vlog "library: removed uninstall entry $f"
        RETIRED=1
    done
    return 0
}
# END vd_retire_uninstall_entry
vd_retire_uninstall_entry
uK=/mnt/us/extensions/VeraDroid-Mini
# 没放干净（镜像 / 挂载还被占着）或镜像连书留着：KUAL 菜单马上要删了，留一份能单独跑的清理脚本在 veradroid/ 里（USB 能看到）；
# 重启 Kindle 后把它拷进 documents 点一下，或者直接重新安装（安装器开头会自己清理）
if [ "$PURGE" != 1 ] && { [ "$UN_PIN" = 1 ] || [ "$LOWSPACE_KEEP_IMG" = 1 ]; } && [ -f "$uK/reclaim.sh" ]; then
    mkdir -p /mnt/base-us/veradroid-mini 2>/dev/null
    cp "$uK/reclaim.sh" /mnt/base-us/veradroid-mini/VeraDroid-Reclaim.sh 2>/dev/null && t "uninstall: 清理脚本留在 veradroid/VeraDroid-Reclaim.sh"
fi
if [ -d "$uK" ] && [ ! -L "$uK" ] && grep -q 'veradroid' "$uK/start.sh" 2>/dev/null; then
    rm -f "$uK/start.sh" "$uK/install.sh" "$uK/repair.sh" "$uK/restore-entry.sh" "$uK/reclaim.sh" "$uK/stop.sh" "$uK/update.sh" "$uK/clear-pin.sh" "$uK/uninstall.sh" "$uK/config.xml" "$uK/menu.json" "$uK/rev"; rmdir "$uK" 2>/dev/null && t "uninstall: 已删除 KUAL 菜单 $uK"
fi
# 换成 loop 系统盘之前的旧目录（$SYS.pre-ext4.*，里面的 rootfs 以前永远不删）、半截安装的残留、删了但还被 loop 抓着的镜像：一起清掉；书不动
type vd_reclaim >/dev/null 2>&1 && vd_reclaim auto
un_space
if [ "$PURGE" = 1 ]; then
    # 内核模块（只是内存里的，重启也会消失）：能卸就卸
    swapoff /dev/zram0 2>/dev/null; for m in binder uinput zram; do grep -q "^$m " /proc/modules && rmmod $m 2>/dev/null; done
    # 安装前的书库清单：有清单、而且清单里每个文件都还在才删备份；少了、或者根本没有清单（无从核对）就留着备份并在屏幕上说
    man=/mnt/base-us/veradroid-mini/state/docs-manifest; [ -f $man ] || man=$man.checked
    [ -f $man ] || man=/mnt/base-us/veradroid-mini-docs-manifest; [ -f $man ] || man=$man.checked   # root-legacy: 老版本安装器写的
    # 我们自己的书库入口（启动入口和它的 .sdr，上面刚删掉）不算少了的书：升级装的清单里有它们，以前因此总说“少了 2 个文件”、留着备份
    miss=0; [ -f $man ] && while IFS= read -r f; do
        case "$f" in "documents/VeraDroid 启动.sh"|"documents/VeraDroid 启动.sh.sdr/"*|documents/VeraDroid-*.sh|documents/VeraDroid-*.sh.sdr/*|documents/VeraDroid-*.sdr/*) continue ;; esac
        [ -e "/mnt/base-us/$f" ] || miss=$((miss + 1)); done < $man
    for f in "/mnt/us/documents/VeraDroid-Mini-Repair.sh" "/mnt/us/documents/VeraDroid-Mini-Install.sh" "/mnt/us/documents/VeraDroid-Mini-Uninstall.sh" \
             "/mnt/base-us/documents/VeraDroid-Mini-Repair.sh" "/mnt/base-us/documents/VeraDroid-Mini-Install.sh" "/mnt/base-us/documents/VeraDroid-Mini-Uninstall.sh"; do
        [ -f "$f" ] && grep -q 'veradroid-mini' "$f" 2>/dev/null && rm -f "$f"
        for d in "$f.sdr" "${f%.sh}.sdr"; do [ -d "$d" ] && [ ! -L "$d" ] && rm -rf "$d"; done
    done
    rm -f /mnt/base-us/veradroid-mini/logs/install-detail.log /mnt/us/veradroid-mini/logs/install.log /mnt/base-us/veradroid-mini/logs/install.log /mnt/base-us/veradroid-mini/logs/autoupdate.log \
          /mnt/base-us/veradroid-mini/logs/*.log /mnt/base-us/veradroid-mini/logs/*.log.old /mnt/base-us/veradroid-mini/state/autoupdate-bootstrap.sh \
          /mnt/base-us/veradroid-mini/state/confirm /mnt/base-us/veradroid-mini/state/launchers-restored 2>/dev/null
    rm -f /mnt/base-us/veradroid-mini-install-detail.log /mnt/base-us/veradroid-mini-install.log /mnt/base-us/veradroid-mini-autoupdate.log /mnt/base-us/veradroid-mini-autoupdate-bootstrap.sh /mnt/base-us/veradroid-mini-confirm /mnt/base-us/veradroid-mini-uninstall.log /mnt/base-us/veradroid-mini-fsck.log 2>/dev/null   # root-legacy
    if [ -f $man ] && [ "$miss" = 0 ]; then
        # 只删安装器按时间起名的那几种（用户改过名的、KEEP 之类一律不动）；Kindle 书库数据库的备份 cc.db.<时间> 也在这里才删
        rm -f /mnt/base-us/veradroid-mini/backup/cc.db.[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9] /mnt/base-us/veradroid-mini-cc.db.[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9] 2>/dev/null   # 后一个 root-legacy
        rm -f /mnt/base-us/veradroid-mini/backup/user-backup-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].tgz /mnt/base-us/veradroid-mini/backup/user-backup.partial /mnt/base-us/veradroid-mini/state/docs-manifest /mnt/base-us/veradroid-mini/state/docs-manifest.checked 2>/dev/null
        # 根目录里老版本的：只删安装器按时间起名的那些，用户改过名的（KEEP 等）不动   root-legacy
        rm -f /mnt/base-us/veradroid-mini-user-backup-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].tgz /mnt/base-us/veradroid-mini-user-backup.partial /mnt/base-us/veradroid-mini-docs-manifest /mnt/base-us/veradroid-mini-docs-manifest.checked 2>/dev/null   # root-legacy
        rmdir /mnt/base-us/veradroid-mini/logs /mnt/base-us/veradroid-mini/state /mnt/base-us/veradroid-mini/backup /mnt/base-us/veradroid-mini 2>/dev/null   # 空了就连文件夹一起拿掉
        sync; say "VeraDroid Mini 已完全卸载（书库一个文件都没少，备份已删除）。$UN_SP" "VeraDroid completely uninstalled (all books intact).$UN_SPEN" 5
    elif [ ! -f $man ]; then
        sync; say "VeraDroid Mini 已卸载。没有找到安装前的书库清单、无法核对书是否齐全：备份全部留在 veradroid-mini/backup/ 里，确认没问题后可以自己删$UN_SP" "VeraDroid uninstalled (no library manifest to check against, backups kept).$UN_SPEN" 5
    else
        sync; say "VeraDroid Mini 已卸载。书库比安装前少了 $miss 个文件：安装前的备份留在 veradroid-mini/backup/ 里$UN_SP" "VeraDroid uninstalled ($miss files missing, backup kept).$UN_SPEN" 5
    fi
    un_home
    exit 0
fi
if [ "$LOWSPACE_KEEP_IMG" = 1 ]; then
    if [ "$LOWSPACE_SHRUNK" = 1 ]; then
        say "空间不够把书拷出来：系统已删除，书和账号还在 veradroid-mini-sys.img 里（已缩到刚好放得下；重新安装会接着用）$UN_SP" "Uninstalled (low space: books kept in veradroid-mini-sys.img)$UN_SPEN" 5
    else
        say "空间不够把书拷出来：系统已删除，书和账号还在 veradroid-mini-sys.img 里（镜像未能缩小，原样保留；重新安装会接着用）$UN_SP" "Uninstalled (low space: books kept in veradroid-mini-sys.img, image not shrunk)$UN_SPEN" 5
    fi
elif [ "$UN_PIN" = 1 ]; then
    say "VeraDroid Mini 已卸载，但还有东西被占用着没能删掉（空间没放出来）：请重启 Kindle，再把 veradroid-mini 文件夹里的 VeraDroid-Reclaim.sh 拷进 documents 点一下（或直接重新安装，安装器会先清理）。书和账号都在。$UN_SP" "Uninstalled, but something is still in use: restart the Kindle, then run veradroid/VeraDroid-Reclaim.sh (or just reinstall).$UN_SPEN" 5
else
    say "VeraDroid Mini 已卸载，书和账号保留。可随时重新安装。$UN_SP" "VeraDroid uninstalled (books and data kept).$UN_SPEN" 5
fi
un_home
exit 0
}
