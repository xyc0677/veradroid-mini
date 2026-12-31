#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# 书库入口“VeraDroid Mini 更新”（反馈 #571）：在 Kindle 原系统里点一下，把 Mini 更新到最新版。
# 入口文件 VeraDroid-Mini-Update.sh 只有一行调用，逻辑都在这里，跟着启动包一起更新。
# 下载、校验、替换全部用 lib/mini-update.sh 的 mini_update_run（和面板“检查更新”同一套），这里只管能不能更新、屏幕提示和收尾：
#  - 冻结着（返回 Kindle 的默认状态）：直接更新，不用先退出。和在 Android 里更新一样只换盘上的文件，留下 update.pending，
#    下次打开时 veradroid.sh 看到它就冷启动，不解冻旧系统。
#  - 没在运行：common.sh 会挂上系统盘，更新完由这里卸掉，不然插电脑时用户存储卸不下来。
#  - 正在运行 / 正在启动：不更新，请用户用面板里的“检查更新”或先返回 Kindle。
#  - 正在返回 Kindle / 正在退出：等它做完再开始。
# 更新期间拿着安装器的锁（state/install.lock，阶段 replace）：这时点启动会等更新做完再用新版本启动；安装器也不会同时跑。
# 整个脚本包在 { } 里：更新会换掉这个文件，sh 要先读完再执行。
{
trap '' PIPE HUP
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH; export PATH
cd / 2>/dev/null
VD=${VD:-/mnt/base-us/veradroid-mini}
LU_W=${LU_W:-/dev/shm/veradroid-mini}                          # common.sh 的 $W
LU_SYS=${LU_SYS:-/mnt/base-us/system/veradroid-mini}           # common.sh 的 $SYS
LU_IMG=${LU_IMG:-/mnt/base-us/veradroid-mini-sys.img}          # common.sh 的 $SYSTEM_IMG
LU_STOPPID=${LU_STOPPID:-/tmp/veradroid-mini-stop.pid}         # 正在跑的 stop.sh
LU_MOUNTS=${LU_MOUNTS:-/proc/mounts}
LU_HOLD=${LU_HOLD:-10}                                         # 结果在屏幕上停几秒
LU_LOG=$VD/logs/library-update.log
LU_T=/tmp/veradroid-mini-libupd.$$
LU_LOCK=$VD/state/install.lock
LU_KEEP=$VD/state/keepawake.orig
LU_BOOT=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)

lu_log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LU_LOG" 2>/dev/null; }
lu_alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }
lu_mounted() { grep -q " $LU_SYS " "$LU_MOUNTS" 2>/dev/null; }

LU_FB=; LU_FONT=; LU_FBWARN=
lu_screen_prep() {
    _lm=; case "$(cat /sys/class/graphics/fb0/name 2>/dev/null)" in hwtcon*) _lm=$VD/bin/fbink-mtk ;; esac
    for _lf in $_lm "$VD/bin/fbink" /mnt/us/koreader/fbink /mnt/us/libkh/bin/fbink; do
        [ -x "$_lf" ] || continue
        "$_lf" -e >/dev/null 2>"$LU_T/fbprobe.err" && { LU_FB=$_lf; break; }
        _lr=$?
        # 用户存储是 noexec 挂载的（common.sh 第一次加载时才改成可执行）：开机后还没启动过 Mini 时，上面的 fbink 原地跑不了
        # （Permission denied，kv-5136 模拟器 12-23 查明），整次更新开头只有英文。拷到内存盘（$LU_T 在 /tmp，收尾时一起删）再跑
        if cp -f "$_lf" "$LU_T/fbink" 2>/dev/null && chmod 755 "$LU_T/fbink" 2>/dev/null && "$LU_T/fbink" -e >/dev/null 2>&1; then
            [ -n "$LU_FBWARN" ] || lu_log "fbink: $_lf does not run in place (rc=$_lr), using a copy in $LU_T"
            LU_FB=$LU_T/fbink; break
        fi
        rm -f "$LU_T/fbink"
        [ -n "$LU_FBWARN" ] || lu_log "fbink probe failed: $_lf rc=$_lr: $(tail -n 1 "$LU_T/fbprobe.err" 2>/dev/null)"
    done
    LU_FBWARN=1
    for _lf in /usr/java/lib/fonts/STHeitiMedium.ttf /usr/java/lib/fonts/STSongMedium.ttf /usr/java/lib/fonts/MYingHeiSMedium.ttf "$VD/fonts/DroidSansFallback.ttf"; do
        [ -f "$_lf" ] && { LU_FONT=$_lf; break; }
    done
}
# 中文用 FBInk 画；画不了就用 eips 写英文（eips 没有中文字形）
lu_say() { # 中文 英文
    [ -n "$LU_FB" ] || lu_screen_prep
    if [ -n "$LU_FB" ] && [ -n "$LU_FONT" ]; then
        "$LU_FB" -q -c -m -M -t regular="$LU_FONT",px=36 "$1" >/dev/null 2>"$LU_T/fb.err" && return 0
        lu_log "fbink rc=$?: $(tail -n 2 "$LU_T/fb.err" 2>/dev/null | tr '\n' ' ')"
    else
        lu_log "no usable fbink (${LU_FB:-none}) or font (${LU_FONT:-none})"
    fi
    eips -c >/dev/null 2>&1; eips 1 3 "VeraDroid Mini: $2" >/dev/null 2>&1
    return 0
}
lu_end() { # 中文 英文 [退出码]
    lu_log "result: $2"
    lu_say "$1" "$2"
    sleep "$LU_HOLD"
    exit "${3:-0}"
}

# running / starting / frozen / none。只看 pid 文件和标记，不用 pgrep
lu_state() {
    if lu_alive "$(cat "$LU_W/starting/pid" 2>/dev/null)"; then echo starting; return 0; fi
    if lu_alive "$(cat "$LU_W/pid" 2>/dev/null)"; then
        if [ -f "$LU_W/frozen" ]; then echo frozen; else echo running; fi
        return 0
    fi
    echo none
}
lu_wait() { # pid 最多几秒
    _lw=0
    while lu_alive "$1" && [ $_lw -lt "$2" ]; do sleep 1; _lw=$((_lw + 1)); done
    ! lu_alive "$1"
}

LU_OWN=; LU_AWAKE=
lu_cleanup() {
    rm -rf "$LU_T"
    if [ -n "$LU_AWAKE" ]; then
        { lipc-set-prop -i com.lab126.powerd preventScreenSaver 0 || lipc-set-prop com.lab126.powerd preventScreenSaver 0; } >/dev/null 2>&1
        rm -f "$LU_KEEP"
    fi
    [ -n "$LU_OWN" ] && rm -rf "$LU_LOCK"
    return 0
}
trap lu_cleanup EXIT
trap 'exit 1' INT TERM

mkdir -p "$VD/logs" "$VD/state" "$LU_T/ctl" 2>/dev/null
[ "$(wc -c 2>/dev/null < "$LU_LOG" || echo 0)" -gt 65536 ] && { tail -c 32768 "$LU_LOG" > "$LU_LOG.t" && mv -f "$LU_LOG.t" "$LU_LOG"; } 2>/dev/null
lu_screen_prep
lu_ver() { head -n 1 "$VD/build" 2>/dev/null | tr -cd 'A-Za-z0-9._-'; }
LU_OLD=$(lu_ver)
lu_log "tap: installed=${LU_OLD:-?} state=$(lu_state) kernel=$(uname -r)"

[ -f "$VD/boot/veradroid.sh" ] || lu_end "这台 Kindle 上没有安装 VeraDroid Mini" "not installed" 1
for _lf in common mini-update; do
    [ -f "$VD/boot/lib/$_lf.sh" ] && sh -n "$VD/boot/lib/$_lf.sh" 2>/dev/null \
        || lu_end "VeraDroid Mini 的程序文件不完整，没法更新

请重新运行“VeraDroid Mini 安装”，书和账号会保留" "program files damaged, run the installer again" 1
done

if ! mkdir "$LU_LOCK" 2>/dev/null; then
    _lb=$(cat "$LU_LOCK/boot" 2>/dev/null)
    if lu_alive "$(cat "$LU_LOCK/pid" 2>/dev/null)" && { [ -z "$_lb" ] || [ "$_lb" = "$LU_BOOT" ]; }; then
        lu_end "VeraDroid Mini 正在安装或更新

请等它做完，不用再点" "an install or update is already running"
    fi
    rm -rf "$LU_LOCK"; mkdir "$LU_LOCK" 2>/dev/null
fi
LU_OWN=1
echo $$ > "$LU_LOCK/pid"; echo "$LU_BOOT" > "$LU_LOCK/boot"; echo replace > "$LU_LOCK/phase"

for _lf in "$LU_W/exiting/pid" "$LU_STOPPID"; do
    _lp=$(cat "$_lf" 2>/dev/null)
    lu_alive "$_lp" || continue
    lu_log "waiting for $_lf (pid $_lp)"
    lu_say "VeraDroid Mini 正在退出，退出完就开始检查更新…" "waiting for it to close..."
    lu_wait "$_lp" 180 || lu_end "VeraDroid Mini 还没退出完，这次没有更新

请过一会儿再点一次" "still closing, try again later" 1
done
LU_ST=$(lu_state)
case "$LU_ST" in
running|starting)
    lu_end "VeraDroid Mini 正在运行，这里不能更新

请在它的下拉面板里点“检查更新”，或者先返回 Kindle 再点这里" "it is running. Return to Kindle first, then tap again" 1 ;;
esac

# 更新时不让 Kindle 进屏保（会断 Wi-Fi）。原来就是 1 的不动；被强行结束时由 veradroid.sh 的 keepawake_heal 放回
if [ "$(lipc-get-prop com.lab126.powerd preventScreenSaver 2>/dev/null)" = 0 ]; then
    echo 0 > "$LU_KEEP"; LU_AWAKE=1
    { lipc-set-prop -i com.lab126.powerd preventScreenSaver 1 || lipc-set-prop com.lab126.powerd preventScreenSaver 1; } >/dev/null 2>&1
fi

LU_R=$LU_T/ctl/mini-update.result
LU_M_CHK="正在检查 VeraDroid Mini 更新…

现在的版本：${LU_OLD:-未知}"
lu_say "$LU_M_CHK" "checking for updates..."
: > "$LU_T/on"
( _ll=$LU_M_CHK; _le="checking for updates..."; _li=0
  while [ -f "$LU_T/on" ]; do
      sleep 2; _li=$((_li + 1)); _ln=$_ll
      _lc=$(cat "$LU_R" 2>/dev/null)
      case "$_lc" in 'RUN|'*) _le="updating, please wait..."; _ln="正在更新 VeraDroid Mini

${_lc#RUN|}

请不要关机，也先别打开 VeraDroid Mini" ;; esac
      [ -f "$LU_T/on" ] || break
      # 下载可能要几分钟，Kindle 自己的界面会把提示盖掉：内容没变也每 10 秒重画一次
      [ "$_ln" = "$_ll" ] && [ $((_li % 5)) != 0 ] && continue
      _ll=$_ln; lu_say "$_ln" "$_le"
  done ) </dev/null >/dev/null 2>&1 &
LU_PP=$!

LU_WASMNT=; lu_mounted && LU_WASMNT=1
(
    . "$VD/boot/lib/common.sh"                  # 没挂系统盘时它会挂上
    t() { lu_log "$*"; }
    X=$LU_T                                     # 进度和结果写到自己的目录，不碰面板“检查更新”的结果
    . "$VD/boot/lib/mini-update.sh"
    if [ -f "$LU_IMG" ] && ! lu_mounted; then
        mini_update_write_res "ERR|系统盘挂不上，请重启 Kindle 后再试"
    else
        mini_update_run
    fi
    if [ "$LU_ST" = none ]; then
        rm -f "$LU_W/update.pending"            # 没有旧的 Android 要换掉，下次本来就是冷启动
        [ -n "$LU_WASMNT" ] || storage_umount
    fi
) </dev/null >>"$LU_LOG" 2>&1
rm -f "$LU_T/on"; wait "$LU_PP" 2>/dev/null
[ "$LU_ST" = none ] && [ -z "$LU_WASMNT" ] && lu_mounted && lu_log "system image still mounted after the update"

LU_RES=$(cat "$LU_R" 2>/dev/null); LU_NEW=$(lu_ver)
case "$LU_RES" in
'OK|updated|'*)
    _ln="下次打开就是新版本"
    [ "$LU_ST" = frozen ] && _ln="下次打开会重新启动一次，比平时慢一些"
    lu_end "VeraDroid Mini 更新完成

${LU_OLD:-旧版本} → $LU_NEW

$_ln" "updated ${LU_OLD:-?} -> $LU_NEW" ;;
'OK|uptodate|'*)
    lu_end "VeraDroid Mini 已经是最新版本

$LU_NEW" "already up to date ($LU_NEW)" ;;
'RUN|'*)
    lu_end "VeraDroid Mini 正在进行另一次更新

请等它做完，不用再点" "another update is running" ;;
'ERR|'*)
    lu_end "VeraDroid Mini 更新没有成功

原因：${LU_RES#ERR|}

可以稍后再点一次重试" "update failed. log: veradroid-mini/logs/library-update.log" 1 ;;
*)
    lu_end "VeraDroid Mini 更新没有成功

更新程序中途退出了，可以稍后再点一次重试" "update stopped. log: veradroid-mini/logs/library-update.log" 1 ;;
esac
}
