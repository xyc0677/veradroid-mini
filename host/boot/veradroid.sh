#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# VeraDroid 主入口。用法：sh veradroid.sh [home | 包名]
#   - 没在跑：暂停 Kindle 界面 → 启动系统 → 打开应用
#   - 冻着：停 Kindle 界面 → 解冻 → 打开应用
#   - 在跑：直接打开应用
# 整个脚本包在 { } 里：sh 先读完再执行，运行中被覆盖也不会读到半截。
{
# 从 SSH / 启动器继承来的多余文件描述符（管道等）会一路漏进 Android 的 zygote；zygote fork 前发现不认识的管道就中止
# （"Unsupported st_mode 4480" / "Unable to construct file descriptor table"），开机随机失败。先全部关掉，只留 0 1 2。
# 只在宿主侧的第一次调用里做。--in-ns 时本进程是新 PID 命名空间里的 1 号，而 /proc 还是宿主的：
# /proc/$$/fd 读到的是 Kindle 的 init 的描述符表。按别人的编号关自己的描述符，会关掉 ash 内部保存的
# 描述符，shell 原地空转、容器永远起不来（PW6 真机实测约三次里一次）。容器进程由 container_start
# 以 </dev/null >>$LOG 2>&1 启动，本来就只有 0 1 2。
case "$1" in --in-ns) ;; *)
for n in $(ls /proc/$$/fd 2>/dev/null); do
    # eval 后面不能再跟 2>/dev/null：ash 会把原来的 stderr 存到 11 号，如果要关的正好是 11 号
    # （启动器漏进来的），busybox ash 1.34 就地死循环（PW6 实测可稳定复现）。
    case "$n" in 0|1|2|*[!0-9]*) ;; *) eval "exec $n>&-" ;; esac
done ;;
esac
# 开机直接进 Android 的逃生口（#527）：10 分钟内连续第 3 次开机，或者 15 分钟还没确认开机成功，就关掉
# direct-boot、把 Kindle 界面起回来。放在最前面、不依赖任何库：后面哪一步卡住都拦得住。见 direct-boot/escape.sh
case "$1" in --in-ns|--in-chroot|--exit) ;; *)
if [ "${VD_DIRECT_BOOT:-0}" = 1 ] && [ -f "${0%/*}/direct-boot/escape.sh" ]; then
    . "${0%/*}/direct-boot/escape.sh"
    if db_escape_check; then db_escape_kindle; exit 0; fi
    rm -f "$DB_W/direct-boot.ok" 2>/dev/null
    ( db_escape_watch "${0%/*}/direct-boot/return-kindle.sh" ) </dev/null >/dev/null 2>&1 &
fi ;;
esac
# 回 Kindle 还没做完就又点了入口（#418 / #417，KO2）：命令监听在子 shell 里同步跑 do_exit，先写 frozen、再 framework_start
# （park 换回 Kindle 框架、等 stored / scanner、叫书库回主页，低内存机型要十几秒）；Kindle 的画面在这一段的开头就贴回去了，
# 用户这时点入口：快速恢复把 thaw 写进 FIFO，监听还在 do_exit 里，2 秒没反应就走原路解冻，和还没做完的 framework_start
# 抢着停 / 起 Kindle 界面——Kindle 的书库画在已经整屏闪刷过的 Android 上（界面重叠），或者 Android 刚出来又被书库盖回去，
# 要再点几次。现在先脱离启动环境，等那次 do_exit 做完（最多 90 秒）再往下走：点一次就够。
case "$1" in --in-ns|--in-chroot|--exit) ;; *)
_xp=$(cat /dev/shm/veradroid-mini/exiting/pid 2>/dev/null)
case "$_xp" in ''|*[!0-9]*) _xp= ;; esac
if [ -n "$_xp" ] && [ "$_xp" != "$$" ] && kill -0 "$_xp" 2>/dev/null && grep -q "veradroid.sh" /proc/$_xp/cmdline 2>/dev/null; then
    if [ -z "$VD_EXIT_WAIT" ] && [ -z "$VERADROID_DETACHED" ] && command -v setsid >/dev/null 2>&1 && command -v env >/dev/null 2>&1; then
        PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH; export PATH
        exec env -i VD_EXIT_WAIT=1 PATH="$PATH" setsid sh "$0" "$@" </dev/null
    fi
    _xt0=$(cut -d' ' -f1 /proc/uptime); _xi=0
    while [ $_xi -lt 180 ] && kill -0 "$_xp" 2>/dev/null && grep -q "veradroid.sh" /proc/$_xp/cmdline 2>/dev/null; do
        usleep 500000 2>/dev/null || sleep 1; _xi=$((_xi + 1))
    done
    echo "[$(date '+%Y-%m-%d %H:%M:%S') up=$_xt0] start requested (${1:-default}), pid $$: return to kindle (pid $_xp) still running, waited $((_xi / 2)) s for it" >> /mnt/base-us/veradroid-mini/logs/start.log 2>/dev/null
fi ;;
esac
# 快速恢复（性能，同完整版 2.0.144）：从书库点进来、Android 冻着、命令监听活着并认 thaw：把恢复交给监听（它已经加载了全部库），
# 这里什么库都不读。2 秒内没看到它开始恢复（监听卡住 / 老版本）就往下走原来的路；两边同时恢复由 $W/thawing 锁挡住。
# 安装器在动文件（install.lock 在）时不走：原来的路会等它装完。
if { [ -z "$1" ] || [ "$1" = home ]; } && [ -z "$VERADROID_DETACHED" ] && [ -z "$VD_NO_FAST_THAW" ] && [ ! -d /mnt/base-us/veradroid-mini/state/install.lock ]; then
    _fw=/dev/shm/veradroid-mini; _fvd=$(cd "$(dirname "$0")/.." && pwd)
    # 监听加载的脚本和磁盘上的一样才交给它（冻结期间更新过脚本就走原路，用新代码）
    _fsig=$(ls -ln "$_fvd/boot/veradroid.sh" "$_fvd/boot/lib" 2>/dev/null | cksum | cut -d' ' -f1)
    # 在线更新装好后回的 Kindle（update.pending）：不交给监听解冻（它加载的是旧脚本），走下面的原路冷启动
    if [ -f $_fw/frozen ] && [ ! -f $_fw/update.pending ] && [ ! -d $_fw/thawing ] && [ -p $_fw/kfb/ctl/cmd ] && [ -s $_fw/cmd.tok ] && grep -qx "thaw $_fsig" $_fw/cmd.caps 2>/dev/null \
       && kill -0 "$(cat $_fw/cmd.pid 2>/dev/null)" 2>/dev/null; then
        _ft0=$(cut -d' ' -f1 /proc/uptime)
        ( echo "$(cat $_fw/cmd.tok) thaw $_ft0" > $_fw/kfb/ctl/cmd 2>/dev/null ) &
        _fwp=$!
        _fi=0
        while [ $_fi -lt 20 ]; do
            { [ -d $_fw/thawing ] || [ ! -f $_fw/frozen ]; } && break
            usleep 100000 2>/dev/null || sleep 1; _fi=$((_fi + 1))
        done
        kill "$_fwp" 2>/dev/null || true
        wait "$_fwp" 2>/dev/null || true
        if [ $_fi -lt 20 ]; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S') up=$_ft0] start requested (${1:-default}), pid $$: android frozen, resumed by the command listener (fast thaw)" >> /mnt/base-us/veradroid-mini/logs/start.log 2>/dev/null
            exit 0
        fi
        echo "[$(date '+%Y-%m-%d %H:%M:%S') up=$_ft0] fast thaw: the command listener did not react in 2 s, starting the normal way" >> /mnt/base-us/veradroid-mini/logs/start.log 2>/dev/null
    fi
fi
# 先脱离启动环境、再加载库（性能，同完整版 2.0.144）：以前先读完 30 个库（约 1 MB 的 shell）和设置，再 exec setsid 把自己重新跑一遍，
# 每次点入口这些库都要解析两遍（PW5 上约 1 秒）。脱离只需要 PATH 和一行 start.log，放在最前面。没有 setsid / env 的固件走下面原来那段。
case "$1" in --in-ns|--in-chroot|--exit) ;; *)
if [ -z "$VERADROID_DETACHED" ] && command -v setsid >/dev/null 2>&1 && command -v env >/dev/null 2>&1; then
    PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH; export PATH
    echo 0 > /proc/$$/oom_score_adj 2>/dev/null
    _vsl=/mnt/base-us/veradroid-mini/logs/start.log; mkdir -p "${_vsl%/*}" 2>/dev/null
    _vim=NOT-mounted; grep -q " /mnt/base-us/system/veradroid-mini " /proc/mounts 2>/dev/null && _vim=mounted
    _vsz=$(stat -c %s /mnt/base-us/veradroid-mini-sys.img 2>/dev/null) && _vim="$_vim size=$_vsz"   # 镜像文件的字节数：哪一次开机后变短的，看这一列
    echo "[$(date '+%Y-%m-%d %H:%M:%S') up=$(cut -d' ' -f1 /proc/uptime)] start requested (${1:-default}), pid $$, image $_vim" >> "$_vsl" 2>/dev/null
    _vt0=; read -r _vt0 _ < /proc/uptime 2>/dev/null   # 点入口的时刻，带给脱离后的进程（再进入 / 冷启动计时，timing.log，S9）
    exec env -i VERADROID_DETACHED=1 VD_T0="$_vt0" PATH="$PATH" setsid sh "$0" "$@" </dev/null
fi ;;
esac
umask 022
VD=${VD:-$(cd "$(dirname "$0")/.." && pwd)}
cd / 2>/dev/null || true
# 加载库失败的兜底（S20，0.4.91：common.sh 在老 BusyBox 的 sh 上语法错误，sh 读到就退出，错误进了没人看的 stderr，
# 启动、面板里的在线更新都跑不了）。库的 stderr 先记到一个临时文件；sh 因为语法错误退出时 EXIT 陷阱照样执行：
# 把错误写进 logs/start.log 和 Kindle 根目录的 veradroid-mini-start-error.log（USB 连电脑直接能看到），
# 普通启动时再在后台跑一次在线更新（mini-update.sh 自己能单独加载，不靠 common.sh），拉到修好的版本，下次点入口就是新版。
_vd_arg1=${1:-}; _vd_lok=0; _vd_lname=common
_vd_lerr=/dev/null; [ -d /dev/shm ] && [ -w /dev/shm ] && _vd_lerr=/dev/shm/veradroid-mini-liberr.$$
vd_libfail() {
    _lf_ts="[$(date '+%Y-%m-%d %H:%M:%S') up=$(cut -d' ' -f1 /proc/uptime 2>/dev/null)]"
    _lf_msg=$(grep -i -e 'error' -e 'unexpected' -e 'not found' "$_vd_lerr" 2>/dev/null | tail -n 3 | tr '\n' ' ')
    _lf_ver=$(cat "$VD/version" 2>/dev/null)
    echo "$_lf_ts start failed (${_vd_arg1:-default}, pid $$, version ${_lf_ver:-?}): boot/lib/$_vd_lname.sh did not load on this device's sh: ${_lf_msg:-no message}" >> "$VD/logs/start.log" 2>/dev/null
    { echo "$_lf_ts VeraDroid Mini 启动失败：boot/lib/$_vd_lname.sh 在这台 Kindle 的 sh 上加载出错（版本 ${_lf_ver:-?}）"
      cat "$_vd_lerr" 2>/dev/null
      echo "处理：已在后台尝试在线更新到最新版本（日志 veradroid-mini/logs/update-rescue.log），过几分钟再点一次 VeraDroid Mini；"
      echo "      还是不行请用离线更新包或重新安装，并把这个文件发给我们。"; } >> "${VD_START_ERRLOG:-/mnt/us/veradroid-mini-start-error.log}" 2>/dev/null
    [ "$_vd_lerr" = /dev/null ] || rm -f "$_vd_lerr"
    case "$_vd_arg1" in --*) return 0 ;; esac
    [ "$(cat "$VD/autoupdate" 2>/dev/null)" = 0 ] && { echo "$_lf_ts update rescue skipped: updates turned off ($VD/autoupdate = 0)" >> "$VD/logs/start.log" 2>/dev/null; return 0; }
    [ -f "$VD/boot/lib/mini-update.sh" ] && sh -n "$VD/boot/lib/mini-update.sh" 2>/dev/null || return 0
    ( cd / && VD=$VD SYS=/mnt/base-us/system/veradroid-mini W=/dev/shm/veradroid-mini MU_RESCUE=1 exec setsid sh -c '
        t() { echo "[$(date "+%Y-%m-%d %H:%M:%S")] rescue: $*" >> "$VD/logs/update-rescue.log"; }
        t "start failed (libraries do not load), trying the online update"
        . "$VD/boot/lib/mini-update.sh" && mini_update_run; t "mini_update_run rc=$?"' ) </dev/null >/dev/null 2>&1 &
    return 0
}
trap '[ "$_vd_lok" = 1 ] || vd_libfail' EXIT
. "$VD/boot/lib/common.sh" 2>>"$_vd_lerr"
for m in settings squashfs memory memkeep appslim slim props freeze idle kmod framework kuihot container input network sleep status cmd watchdog afterboot splash bootwatch diagboot mini-diag mini-update compile energy readstat tz tester bgnice; do _vd_lname=$m; . "$VD/boot/lib/$m.sh" 2>>"$_vd_lerr"; done
_vd_lname=host_trim; [ -f "$VD/boot/lib/host_trim.sh" ] && . "$VD/boot/lib/host_trim.sh" 2>>"$_vd_lerr"
_vd_lok=1; trap - EXIT; [ "$_vd_lerr" = /dev/null ] || rm -f "$_vd_lerr"
mkdir -p $SYS $W
# 上次停在某个应用时留下的“当前应用显示参数”不带进这一次（开机时前台是桌面；appprof.sh）。
# 解冻（Android 冻着、还活着）时不删：显示桥一直在跑，手里还是那个应用的参数（比如微信读书的 KFB_MODE=1 / FLASH=6）。以前这里删了，
# 解冻后打开桌面时 appprof_fg 比较“新 = 全局、旧 = 空”判成“same as before”，不发 SET，桌面就一直用那个应用的刷新参数。
# 冷启动在下面另外删（同 pw6 / k49 的 3153aa9）。
_p=$(cat $W/pid 2>/dev/null); if ! { [ -f $W/frozen ] && [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null; }; then rm -f $SYS/settings.app $W/appprof.pkg $W/single_app.started $W/single_app.restarts $W/single_app.restarts.tmp; fi
settings_load; _vd_slsig=$(settings_sig)
perf_mark "libs loaded (${1:-}, pid $$${VERADROID_DETACHED:+, detached})"

# 第二阶段：在新命名空间里
if [ "$1" = "--in-ns" ]; then run_in_ns "$2" "$3" "$4"; exit 1; fi
if [ "$1" = "--in-chroot" ]; then HOSTNS=1 run_in_ns "$2" "$3" "$4"; exit 1; fi
# 回到 Kindle 的后备入口（action.sh exit_send：命令监听 8 秒没接走 exit）：在这个新进程里直接做 do_exit
if [ "$1" = "--exit" ]; then
    ( : >>"$LOG" ) 2>/dev/null && exec >>$LOG 2>&1
    t "return to kindle: the command listener did not take exit, doing it directly (pid $$)"
    do_exit; exit 0
fi

# 日志只留最近约 512 KB：以前从不清理，低内存机型上看门狗每 20 秒还写一行
[ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 1048576 ] && { tail -c 524288 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"; }
# 日志写不进去（系统盘只读 / 挂载点不可写）或上一次 stop.sh 正在卸载系统盘时，不先打开系统盘上的 $LOG，改写 tmpfs，
# 避免新启动在 stop.sh 卸载窗口期占住 $LOG 导致 umount 失败 / loop 残留（等后面 stop.sh 跑完再 log_reopen）
_st_p=$(cat /tmp/veradroid-mini-stop.pid 2>/dev/null)
if [ -n "$_st_p" ] && [ "$_st_p" != "$$" ] && [ "$_st_p" != "$PPID" ] && kill -0 "$_st_p" 2>/dev/null && grep -q stop /proc/$_st_p/cmdline 2>/dev/null; then
    exec >>/tmp/veradroid-mini-stop.log 2>&1
elif ( : >>"$LOG" ) 2>/dev/null; then exec >>$LOG 2>&1
else vd_slog "cannot write $LOG (system image read-only or missing?): logging to /tmp/veradroid-mini-start.log"; exec >>/tmp/veradroid-mini-start.log 2>&1; fi
# 脱离启动环境：新会话、干净环境、oom 调成 0，不被书库启动器的进程组牵连
if [ -z "$VERADROID_DETACHED" ]; then
    echo 0 > /proc/$$/oom_score_adj 2>/dev/null
    vd_slog "start requested (${1:-$SYSTEM_APP}), pid $$, image $(grep -q " $SYS " /proc/mounts && echo mounted || echo NOT-mounted)"
    # 没有 setsid / env 时 exec 失败，sh 当场退出、没有任何提示：先看在不在，不在就不脱离，原地接着启动
    if command -v setsid >/dev/null 2>&1 && command -v env >/dev/null 2>&1; then
        _vt0=; read -r _vt0 _ < /proc/uptime 2>/dev/null
        exec env -i VERADROID_DETACHED=1 VD_T0="$_vt0" PATH="$PATH" setsid sh "$0" "$@" </dev/null
    fi
    vd_slog "no setsid/env on this firmware: starting without detaching"
    VERADROID_DETACHED=1
fi
echo "== $(date) start app=${1:-$SYSTEM_APP} up=$(cut -d' ' -f1 /proc/uptime)"
APP=${1:-$SYSTEM_APP}
if [ -z "$1" -o "$1" = home ] && [ -n "${SINGLE_APP:-}" ] && [ "$SINGLE_APP" != none ]; then
    APP=$SINGLE_APP
fi

# Kindle 正在关机 / 重启（/etc/upstart/shutdown.conf 第一步写 /tmp/shutdown_in_progress）：这时不能再启动——会把系统盘重新挂到
# /mnt/base-us 上，Kindle 卸不掉用户存储，关机卡住；而且关机钩子（vdshutwatch）一启动就看到这个标记，立刻用 --shutdown 把刚起来的
# Android 停掉，并且不恢复 Kindle 界面（volumd / awesome 一直停着，屏幕不动、USB 也不通，只能强制重启。用户诊断 里
# "started" 之后 0.3 秒 stop.sh 被一个已经退出的父进程调用、之后再点启动没有任何反应，和这条路径吻合，但没法确证）。标记在、关机任务却没在跑 = 残留的标记：照常启动，但不挂关机钩子。
kindle_shutting_down() {
    [ -e /tmp/shutdown_in_progress ] || return 1
    initctl status shutdown 2>/dev/null | grep -q 'start/' && return 0
    case "$(runlevel 2>/dev/null | awk '{print $2}')" in 0|6) return 0 ;; esac
    return 1
}
if kindle_shutting_down; then
    t "kindle is shutting down (/tmp/shutdown_in_progress): not starting"
    vd_notice "Kindle 正在关机 / 重启，VeraDroid 不启动" "Kindle is shutting down: VeraDroid not started" 5
    exit 0
fi

# 安装 / 更新正在替换文件（bootstrap.sh 持有安装锁，阶段 replace / wait，或老安装器已经写了 incomplete 标记）：这时启动会和安装器抢同一套文件。
# 以前：刚起来的 Android 被安装器随后的 stop.sh 关掉（屏幕上没有任何解释）；或者把还在解压的新系统当成“上次安装中断”回退掉，
# 安装器接着把新版本号写进回退后的旧程序目录（版本号和实际文件对不上，自动更新以后再也不会更新它）。
# 现在：屏幕上说明在等什么，等安装器结束（最多 30 分钟）再用装好的版本启动。还在下载（check / download），或者自动更新在等用户
# 离开 Android（wait，它只在 Android 冻结 / 退出时才动手）时照常启动。
installer_busy() {
    # 安装锁在 veradroid/state/；老版本的安装器（用户手里的旧离线包）还锁在根目录
    for IL in /mnt/base-us/veradroid-mini/state/install.lock /mnt/base-us/veradroid-mini-install.lock; do   # root-legacy
        [ -f $IL/pid ] || continue    # 没有安装锁（几乎总是）：不为读一个不存在的文件起进程
        ip=$(cat $IL/pid 2>/dev/null); [ -n "$ip" ] && kill -0 "$ip" 2>/dev/null || continue
        [ "$(cat $IL/boot 2>/dev/null)" = "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" ] || continue
        IPHASE=$(cat $IL/phase 2>/dev/null)
        case "$IPHASE" in check|download|wait|done) continue ;; replace) return 0 ;; esac
        # 不写阶段的老安装器：只认已经开始替换文件的
        { [ -f /mnt/base-us/veradroid-mini/state/install.incomplete ] || [ -f /mnt/base-us/veradroid-mini-install.incomplete ]; } && return 0   # root-legacy
    done
    return 1
}
if [ -z "$VD_INSTWAITED" ] && installer_busy; then
    t "installer pid $ip is ${IPHASE:-replacing files}: waiting for it before starting"
    exec >>/tmp/veradroid-mini-stop.log 2>&1          # 安装器要停 Android、卸载系统盘：这里不能开着系统盘上的日志
    splash "VeraDroid 正在安装更新，装完会自动启动（约 1–3 分钟）" 36 || eips 1 2 "VeraDroid: installing an update, will start when done" >/dev/null 2>&1
    i=0
    while installer_busy && [ $i -lt 360 ]; do sleep 5; i=$((i + 1)); done
    if installer_busy; then
        t "installer still running after $((i * 5))s: not starting"
        vd_notice "VeraDroid 更新还没装完，请稍后再点“VeraDroid 启动”" "VeraDroid: update still installing, try again later"
        exit 1
    fi
    t "installer finished after $((i * 5))s, starting"
    cd /
    VD_INSTWAITED=1 exec sh /mnt/base-us/veradroid-mini/boot/veradroid.sh "$@"   # 装好的（或安装器回退后的）那一版
fi

# 安装器被强行结束（SIGKILL、断电）时它的 EXIT 清理没跑：临时目录 veradroid-install.<pid>（整包 + 解开的 ~290 MB）和过期的安装锁
# 一直留到下一次安装，老机型的小存储上很占地方。这里没有安装器在跑（上面已经等过）：持有者不在这次开机里活着的都删掉。
installer_leftovers() {
    il_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
    il_lp=$(cat /mnt/base-us/veradroid-mini/state/install.lock/pid 2>/dev/null)
    if [ -d /mnt/base-us/veradroid-mini/state/install.lock ] && { [ -z "$il_lp" ] || ! kill -0 "$il_lp" 2>/dev/null || [ "$(cat /mnt/base-us/veradroid-mini/state/install.lock/boot 2>/dev/null)" != "$il_boot" ]; }; then
        rm -f /mnt/base-us/veradroid-mini/state/install.lock/pid /mnt/base-us/veradroid-mini/state/install.lock/boot /mnt/base-us/veradroid-mini/state/install.lock/phase
        rmdir /mnt/base-us/veradroid-mini/state/install.lock 2>/dev/null && il_lp= && t "removed a stale install lock"
    fi
    [ -d /mnt/base-us/veradroid-mini/state/install.lock ] && return 0      # 有活着的安装器：它自己管
    for il_d in /mnt/base-us/veradroid-mini/state/install.[0-9]*; do
        [ -d "$il_d" ] || continue
        il_p=${il_d##*.}; case "$il_p" in *[!0-9]*) continue ;; esac
        kill -0 "$il_p" 2>/dev/null && [ -n "$(find "$il_d" -mmin -2 2>/dev/null | head -1)" ] && continue   # 无锁的老安装器还在写
        il_mb=$(du -sm "$il_d" 2>/dev/null | cut -f1)
        case "$il_d" in /mnt/base-us/veradroid-mini/state/install.[0-9]*) rm -rf "$il_d" && t "removed an interrupted installer's temp dir $il_d (${il_mb:-?} MB)" ;; esac
    done
}
installer_leftovers 2>/dev/null
# 安装器被硬杀（SIGKILL）时它恢复防休眠的 EXIT 陷阱没跑：preventScreenSaver 一直是 1，电源键再也进不了屏保（社区报告，模拟器复现）。
# 安装器动它之前把原值记在 state/keepawake.orig、正常结束时删掉。这里还看到它、又没有活着的安装器（上面已经等过 / 清过锁），就放回原值。
keepawake_heal() {
    kh_f=/mnt/base-us/veradroid-mini/state/keepawake.orig
    [ -f $kh_f ] || return 0
    [ -d /mnt/base-us/veradroid-mini/state/install.lock ] && return 0
    kh_v=$(cat $kh_f 2>/dev/null); case "$kh_v" in 0|1) ;; *) kh_v=0 ;; esac
    lipc-set-prop -i com.lab126.powerd preventScreenSaver "$kh_v" >/dev/null 2>&1 && rm -f $kh_f && t "restored preventScreenSaver=$kh_v left by an installer that was killed"
}
keepawake_heal 2>/dev/null
# 自愈旧版本/异常退出残留的 disableInterfaces.wifi=(1)，避免 KPW3/KO3 一直连不上 Wi-Fi
[ "$(wifi_dis wifi 2>/dev/null)" = 1 ] && wifi_restore_iface 2>/dev/null && t "wifi: cleared stale disableInterfaces.wifi=1 at start"
# 旧版本留下的 wifid enable=0（会跨重启保留，原系统打不开 Wi-Fi）：启动时交还。放后台（性能）：要问 Kindle 三次 lipc，和启动没有先后关系
( wifi_wifid_heal 2>/dev/null ) </dev/null 3>&- &
# 电源键进不了屏保的另一种情况：preventScreenSaver 是 1（例如旧安装器未写 keepawake.orig 就被中断或未带 -i 恢复失败，KV 0.4.26 反馈：电源键不能锁屏但磁吸盖可锁）：
# 只要不是 SSH 调试防休眠（/var/tmp/veradroid-mini-ssh/keep-awake），启动时自动恢复为 0，确保电源键立即可锁屏。
if [ "$(lipc-get-prop com.lab126.powerd preventScreenSaver 2>/dev/null)" = 1 ]; then
    if [ -f /var/tmp/veradroid-mini-ssh/keep-awake ]; then
        t "note: powerd preventScreenSaver=1 at start (kept: SSH diagnostic keep-awake active)"
    else
        lipc-set-prop -i com.lab126.powerd preventScreenSaver 0 >/dev/null 2>&1 \
            || lipc-set-prop com.lab126.powerd preventScreenSaver 0 >/dev/null 2>&1 || true
        t "sleep: cleared stale powerd preventScreenSaver=1 -> 0 at start so power button can lock screen"
    fi
fi

# 把输出接回系统盘上的日志（之前为了让 stop.sh 能卸载系统盘挪到了 /tmp）。系统盘没挂上时不接：exec 重定向失败会让整个脚本退出，
# 也不要在镜像下面的裸目录里建一个日志文件。
log_reopen() { if [ -d "$SYS" ] && { [ ! -f "$SYSTEM_IMG" ] || grep -q " $SYS " /proc/mounts; } && ( : >>"$LOG" ) 2>/dev/null; then exec >>$LOG 2>&1; fi; }
open_app() { echo "$APP" > $X/ctl/app.tmp && mv -f $X/ctl/app.tmp $X/ctl/app; t "open: $APP"; }

start_helpers() {
    # vd_timeout 认哪种 timeout 写法只在这里探测一次，结果导出给后面起的看门狗、休眠监视、命令监听：以前调用多在 $(…) 或管道的
    # 子 shell 里，探测结果存不回主进程，于是每次都重跑一遍 timeout 5 true（走查 12-25 按函数的表：看门狗里 timeout 排第三）。
    if type vd_timeout >/dev/null 2>&1; then
        vd_timeout 1 true >/dev/null 2>&1 || true
        if [ -n "${VD_TMO:-}" ]; then export VD_TMO; fi                 # 新机型 / k49 两条线的变量名
        if [ -n "${VD_TMO_STYLE:-}" ]; then export VD_TMO_STYLE; fi     # 老机型线和 Mini 的变量名
    fi
    rm -rf $W/exiting $W/exit.ack $W/wcover.stuck     # 上一次回到 Kindle 的锁（do_exit）：解冻 / 重新开始后不再算数
    # 命令监听交接（冻结期间旧的还活着）：旧的一结束就马上起新的，中间不再隔着看门狗、休眠监视那几样；交接期间
    #  - 自己先把 FIFO 以读写方式拿住，旧监听没读走的命令不会因为“没人开着 FIFO”被内核丢掉，新监听接着读；
    #  - 留 $W/cmd.handoff，手势脚本（action.sh send）看到它就等新监听把 pid 和密钥写好再发，而不是带着旧密钥发或者干脆不发。
    # 以前旧监听在这里被结束、新监听要等下面几样都起完才起：回来后第一下下拉总是丢（走查 0.4.121）。
    _sh_up=; read -r _sh_up _ < /proc/uptime 2>/dev/null; echo "${_sh_up%%.*}" > $W/cmd.handoff 2>/dev/null   # 里面是开机秒数：超过 5 秒的记号不算（撤记号的小进程万一没跑完）
    echo "${_sh_up%%.*}" > $W/helpers.up 2>/dev/null   # 这一批常驻脚本是什么时候起的（开机秒数）：刚回来的头 30 秒里，完整面板的快路多等一会儿（cmd.sh android_panel_open）
    _sh_hold=0
    if [ -p $X/ctl/cmd ]; then { exec 8<>$X/ctl/cmd; } 2>/dev/null && _sh_hold=1; fi
    kill $(cat $W/cmd.pid 2>/dev/null) 2>/dev/null
    rm -f $W/cmd.tok
    if [ "$_sh_hold" = 1 ]; then cmd_listen 8>&- & else cmd_listen & fi
    echo $! > $W/cmd.pid
    # 新监听写好密钥（或 3 秒到了）就撤掉交接记号；FIFO 由这个小进程再拿 3 秒，本进程这就放手（后面起的几样不继承它）
    ( _hw=0; while [ ! -s $W/cmd.tok ] && [ $_hw -lt 30 ]; do usleep 100000 2>/dev/null || sleep 1; _hw=$((_hw + 1)); done
      rm -f $W/cmd.handoff; sleep 3 ) </dev/null >/dev/null 2>&1 3>&- &
    [ "$_sh_hold" = 1 ] && exec 8>&-
    watchdog &
    echo $! > $W/watchdog.pid
    # 解冻：上一轮的看守（冻结后它自己会退）。它退了以后 pid 号可能已经给了别的进程：只结束命令行还是 veradroid.sh 的
    gp=$(cat $W/guard.pid 2>/dev/null); [ -n "$gp" ] && grep -q "boot/veradroid.sh" /proc/$gp/cmdline 2>/dev/null && kill "$gp" 2>/dev/null
    wd_guard &                                         # 看门狗的看守（watchdog.sh）
    echo $! > $W/guard.pid
    sleep_watch &
    echo $! > $W/sleep.pid
    type usb_watch_start >/dev/null 2>&1 && usb_watch_start   # 插 USB 线时问要不要切到 USB 传输（usb.sh）
    # 插着电脑时回过 Kindle 再进来：powerd 可能还以为在 USB 传输，电源键不理（#394，usb.sh usb_drive_heal）。后台查一次
    type usb_drive_heal >/dev/null 2>&1 && { ( usb_drive_heal start ) </dev/null 3>&- & }
    if [ "${VDMEMD:-1}" != 0 ] && [ -x "$VD/bin/vdmemd" ]; then
        _vmp=$(cat "$W/vdmemd.pid" 2>/dev/null)
        if ! { [ -n "$_vmp" ] && kill -0 "$_vmp" 2>/dev/null; }; then
            ( cd / && exec env VDMEMD_FREEZE="${VDMEMD_FREEZE:-1}" VDMEMD_PARASITE="${VDMEMD_PARASITE:-1}" VDMEMD_EXCLUDE="${VDMEMD_EXCLUDE:-}" IDLE_FREEZE_EXCLUDE="${IDLE_FREEZE_EXCLUDE:-}" "$VD/bin/vdmemd" -w "$W" -x "$X" ) </dev/null >>$W/vdmemd.log 2>&1 &
            echo $! > "$W/vdmemd.pid"
        fi
    fi
    [ -f "$VD/boot/lib/vdd.sh" ] && . "$VD/boot/lib/vdd.sh" && vdd_start
    # 关机钩子：Kindle 关机 / 重启时先停 Android、卸载系统盘，否则 /mnt/base-us 卸不掉（EBUSY），用户存储会脏。
    # 冻结期间也要留着（do_exit 不杀它）。cwd 设成 /、输出写 tmpfs：自己绝不能占着 /mnt/base-us 或系统盘。
    swp=$(cat $W/shutw.pid 2>/dev/null)   # busybox: kill -0 "" 也返回 0，空 pid 要单独判断
    if [ -e /tmp/shutdown_in_progress ]; then
        t "stale /tmp/shutdown_in_progress (no shutdown running): shutdown hook not armed for this run"
    elif [ -x $VD/bin/vdshutwatch ] && ! { [ -n "$swp" ] && kill -0 "$swp" 2>/dev/null; }; then
        # 关机时跑的是 tmpfs 里的 stop.sh 副本：sh 会一直开着脚本文件，不能让它自己占住 /mnt/base-us
        cp $VD/boot/stop.sh $W/stop-shutdown.sh
        ( cd / && exec $VD/bin/vdshutwatch env VD=$VD sh $W/stop-shutdown.sh --shutdown ) </dev/null >>$W/shutw.log 2>&1 &
        echo $! > $W/shutw.pid
    fi
    host_oom_protect      # watchdog.sh：宿主进程不让 lowmemorykiller 挑中
}


# 完整版与 Mini 共存保护（社区 KPW6 反馈：重启后先开完整版再退回 Kindle 冻结在内存，再开 Mini 卡 12%）：
# 两者共用 /dev/vndbinder（只能有一个 servicemanager）、uinput、epd 和 zram。启动或解冻 Mini 前若完整版仍活着/冻着，先干净停掉完整版。
peer_edition_stop() {
    _pw=/dev/shm/veradroid
    _pvd=/mnt/base-us/veradroid
    _psp=; [ -f /tmp/veradroid-stop.pid ] && _psp=$(cat /tmp/veradroid-stop.pid 2>/dev/null)
    _pi=0
    while [ -n "$_psp" ] && kill -0 "$_psp" 2>/dev/null && grep -q stop /proc/$_psp/cmdline 2>/dev/null; do
        [ $_pi -eq 0 ] && t "coexist: waiting for full VeraDroid stop.sh (pid $_psp)"
        _pi=$((_pi + 1)); [ $_pi -gt 60 ] && break
        sleep 1
    done
    _pp=; [ -f "$_pw/pid" ] && _pp=$(cat "$_pw/pid" 2>/dev/null)
    if { [ -n "$_pp" ] && kill -0 "$_pp" 2>/dev/null; } || [ -f "$_pw/frozen" ] || [ -d "$_pw/starting" ]; then
        t "coexist: full VeraDroid is active/frozen (pid ${_pp:-none}): stopping it before starting Mini"
        splash "正在关闭完整版 VeraDroid，切换到 Mini…" 36 || eips 1 2 "Stopping full VeraDroid before starting Mini..." >/dev/null 2>&1
        if [ -f "$_pvd/boot/stop.sh" ]; then
            VD="$_pvd" VD_STOP_REASON="switch-to-mini" sh "$_pvd/boot/stop.sh" >/dev/null 2>&1
        elif [ -n "$_pp" ]; then
            kill -9 "$_pp" 2>/dev/null
        fi
    fi
}
peer_edition_stop
perf_mark "start checks done"

# Android 还在（冻着 / 在跑）时的恢复，包成函数（同完整版）：书库入口发现冻着时直接交给命令监听（它已经加载了全部库）在那边调用，
# 不用再起一个 sh 把库读一遍（cmd.sh 的 thaw）。从这里调用时行为和以前一样：恢复完 exit 0，否则往下冷启动。
vd_resume() {
P=$(cat $W/pid 2>/dev/null)
# 社区（KPW6 KUAL 越狱）：“不时出 bug 之后点启动就进不去系统，只能用更新脚本进”。更新脚本能进是因为它先完整 stop.sh、再冷启动；
# 而“启动”看到 Android 还在（冻着或在跑）就只解冻 / 打开应用——那个 Android 要是已经坏了（system_server / surfaceflinger 没了、
# 容器 init 早就退出而 pid 号被别的进程用了），解冻出来还是坏的，怎么点都一样。现在先看一眼：坏了就和更新脚本一样完整停掉再冷启动。
# system_server / surfaceflinger 崩了以后 init 会重启 zygote，zygote 再拉起 system_server：这 10–40 秒里点“启动”/ 解冻，
# 以前当成“坏了”，完整 stop.sh（老机型还要冷启动 Kindle 框架，PW4 上 3 分多钟）再冷启动（GitHub #7）。现在：没冻着、zygote 在，
# 第一次看到缺就记下时间（$W/unusable.since），UNUSABLE_GRACE_S（45 秒）内当它在自己重启，照常解冻 / 打开应用；还缺才判坏。
android_unusable() { # 输出原因；能用时什么都不输出
    au_pr=${VD_TEST_PROC:-/proc}
    au_c=$(cat $au_pr/$P/comm 2>/dev/null)
    [ "$au_c" = init ] || { rm -f $W/unusable.since; echo "pid $P is '$au_c', not the container's init"; return 0; }
    [ -f $W/booted ] || return 0                   # 还在开机：不判断
    au_l=$(cat $FZ/cgroup.procs 2>/dev/null); [ -n "$au_l" ] || au_l=$(ns_pids 2>/dev/null)
    [ -n "$au_l" ] || return 0
    au_ss=; au_sf=; au_zy=
    # 一次读完所有进程名（同完整版；以前每个进程起一个 cat，几十个，解冻前要 0.3–0.4 秒）
    au_cm=" $(for au_p in $au_l; do echo "$au_pr/$au_p/comm"; done | xargs cat 2>/dev/null | tr '\n' ' ') "
    case "$au_cm" in *" system_server "*) au_ss=1 ;; esac
    case "$au_cm" in *" surfaceflinger "*) au_sf=1 ;; esac
    case "$au_cm" in *" zygote "*|*" zygote64 "*|*" main "*) au_zy=1 ;; esac
    if [ -n "$au_ss" ] && [ -n "$au_sf" ]; then rm -f $W/unusable.since; return 0; fi
    if [ -n "$au_zy" ] && [ ! -f $W/frozen ] && [ ! -f $W/saver_frozen ]; then
        au_now=$(cut -d. -f1 $au_pr/uptime 2>/dev/null); au_s=$(cat $W/unusable.since 2>/dev/null)
        # 没记过、或者是 5 分钟以前另一回记的（那回后来好了，没人再来看）：从现在算
        case "$au_s" in ''|*[!0-9]*) au_s=$au_now ;; esac
        [ "$au_now" -ge "$au_s" ] 2>/dev/null && [ $((au_now - au_s)) -le 300 ] || au_s=$au_now
        echo "$au_s" > $W/unusable.since
        if [ -n "$au_now" ] && [ $((au_now - au_s)) -lt "${UNUSABLE_GRACE_S:-45}" ]; then
            t "android (pid $P): system_server / surfaceflinger missing for $((au_now - au_s))s but zygote is up: restarting by itself, not stopping it" >&2
            return 0
        fi
    fi
    rm -f $W/unusable.since
    [ -n "$au_ss" ] || echo "system_server is gone"
    [ -n "$au_sf" ] || echo "surfaceflinger is gone"
    return 0
}
# 在线更新装好以后回的 Kindle（watchdog.sh do_exit 照常冻结，update.pending 留着，#418）：这次进来不解冻旧 Android，
# 往下走冷启动——stop.sh --stale 先停掉冻着的那个，再用盘上已经换好的脚本 / MiniStub / system.sqsh 开机，标记在那里消费。
if [ -n "$P" ] && [ -f $W/frozen ] && [ -f $W/update.pending ] && kill -0 $P 2>/dev/null && ! { [ -d $W/starting ] && vd_lock_alive "$(cat $W/starting/pid 2>/dev/null)"; }; then
    t "android (pid $P) frozen with an online update pending: cold start to apply it (not thawing the old system)"
    vd_slog "online update pending: cold start instead of thaw"
    P=
fi
if [ -n "$P" ] && kill -0 $P 2>/dev/null && ! { [ -d $W/starting ] && vd_lock_alive "$(cat $W/starting/pid 2>/dev/null)"; }; then
    au_why=$(android_unusable | tr '\n' ';')
    perf_mark "usable check done"
    if [ -n "$au_why" ]; then
        t "android (pid $P) is not usable ($au_why): stopping it completely and starting again (like the installer does)"
        vd_slog "android was not usable ($au_why): full stop + cold start"
        splash "VeraDroid 上次运行出了问题，正在重新启动…" 36 || eips 1 2 "VeraDroid: restarting after a problem" >/dev/null 2>&1
        exec >>/tmp/veradroid-mini-stop.log 2>&1
        VD_STOP_REASON="start: android not usable ($au_why)" sh $VD/boot/stop.sh >/dev/null 2>&1
        # 系统盘挂不回来：这一轮的日志还在 /tmp，诊断包里看不到；把 stop 的日志尾巴留进 start.log（在 Kindle 盘上，GitHub #7）
        storage_mount || { tail -c 16384 /tmp/veradroid-mini-stop.log >> "$VD_START_LOG" 2>/dev/null; }
        log_reopen
        P=
    fi
fi
if [ -n "$P" ] && kill -0 $P 2>/dev/null; then
    if [ -f $W/frozen ]; then
        # 解冻也只允许一个流程：冻结时连点两次“启动”，以前会起两套看门狗 / 休眠监视，还可能把 core_pattern 的原值盖掉
        if ! mkdir $W/thawing 2>/dev/null; then
            op=$(cat $W/thawing/pid 2>/dev/null)
            if vd_lock_alive "$op"; then t "already thawing (pid $op), ignored"; framework_paused || vd_notice "VeraDroid 正在恢复，请稍候" "VeraDroid is resuming, please wait" 5; exit 0; fi
            t "stale thaw lock (pid ${op:-?}), taking over"
        fi
        echo ${VD_SELF:-$$} > $W/thawing/pid
        trap 'rm -f $W/thawing/pid; rmdir $W/thawing 2>/dev/null' EXIT
        t "thaw requested"
        # 冻结期间插了电脑、正在为 USB 传输完全停掉 Android（usb.sh usb_fz_start，按着 volumd）：不解冻，让它做完
        if type usb_hold_active >/dev/null 2>&1 && usb_hold_active; then
            t "thaw: android is being stopped for USB transfer (computer attached), not thawing"
            vd_notice "已连接电脑：VeraDroid 正在为 USB 传输退出，拔线后再打开" "Computer attached: VeraDroid is closing for USB transfer, open it again after unplugging" 5
            exit 0
        fi
        # 从这里起就是解冻：冻结期间的插电脑监听停掉（解冻后 volumd 停着，插线交给 usb_watch）
        type usb_fz_stop >/dev/null 2>&1 && usb_fz_stop
        # #417（同完整版 #403）：书库入口的快速恢复在命令监听里调 vd_resume，监听是冷启动时起的，继承了下面冷启动设的
        # FRAMEWORK_AFTER_SAVE（开机画面 splash_bg）。解冻时不能画：它在后台用 FBInk 直接写 fb0、还会 touch ctl/sleep，画在解冻的
        # 整屏闪刷之后，显示桥只按差异局部刷新，微信读书只重画变了的行，就和开机画面叠在一起（或一直停在开机画面）
        FRAMEWORK_AFTER_SAVE=
        framework_stop
        perf_mark "thaw: framework_stop done"
        # Kindle OS 自动旋转（如 Scribe/KO3）可能把 fb0/rotate 翻到 2：解冻回 Android 前归零，防止显示与触摸 180° 倒置
        if type fb_rot_fix >/dev/null 2>&1; then fb_rot_fix "thaw"
        elif [ -w /sys/class/graphics/fb0/rotate ] && [ "$(cat /sys/class/graphics/fb0/rotate 2>/dev/null | tr -dc '0-9')" = "2" ]; then
            echo 0 > /sys/class/graphics/fb0/rotate 2>/dev/null && t "thaw: reset fb0/rotate 2 -> 0"
        fi
        type host_amazon_pause >/dev/null 2>&1 && host_amazon_pause || true
        perf_mark "thaw: amazon_pause done"
        # 不再画“正在恢复”（同完整版 2.0.144）：那一屏整屏清屏 + 文字，PW5 模拟器上要 1–3 秒，都算在“再进 Android”里；
        # 解冻完马上整屏闪刷 Android 的画面（下面 epd_send FULL），不会留 Kindle 书库的残影
        # 冻结期间积压的触摸丢掉；解冻后让容器整屏重画
        touch $X/ctl/sleep
        input_grab
        # 低内存 Mini（返回 Kindle 时冻结 + 停框架，settings.sh mini_freeze_return_ok）：Java 框架正在退出，内存紧时等它让出内存再解冻
        # （最多 4 秒），不然微信读书从 zram 换回来的页和退出中的 cvm 抢同一块内存。内存够（MemAvailable >= THAW_CVM_WAIT_KB，默认 150 MB，
        # PW5 模拟器上 cvm 还在时就有 ~200 MB）就不等：cvm 退出要好几秒（模拟器 1–5 秒），以前全算在“再进 Android”里
        if [ "$(cat $FWD/mode 2>/dev/null)" = stop ] && pidof cvm >/dev/null 2>&1; then
            _tma=$(awk '/^MemAvailable:/ { print $2; exit }' /proc/meminfo 2>/dev/null)
            if [ "${_tma:-0}" -ge "${THAW_CVM_WAIT_KB:-153600}" ] 2>/dev/null; then
                t "thaw: kindle framework still exiting, ${_tma} kB available: not waiting for it"
            else
                _tw=0; while pidof cvm >/dev/null 2>&1 && [ $_tw -lt 16 ]; do usleep 250000; _tw=$((_tw + 1)); done
                [ $_tw -gt 0 ] && t "thaw: waited $((_tw * 250)) ms for the kindle framework to exit (${_tma:-?} kB available)"
            fi
        fi
        perf_mark "thaw: cvm wait done"
        # 先把钉住的应用的 swappiness 放回去，再（THAW_SWAPIN=1 且有 bin/vdswapin 时，默认关）把系统和前台应用冻着时换进 zram 的页一次读回来（freeze.sh thaw_swapin）
        type fz_mem_unpark >/dev/null 2>&1 && fz_mem_unpark
        type thaw_swapin >/dev/null 2>&1 && thaw_swapin
        perf_mark "thaw: swapin done"
        android_thaw
        perf_mark "thaw: android_thaw done"
        # 显示桥 / 触摸前端每次开机最多自动重启 3 次（watchdog.sh）：开着几天的 Android 用完了次数，屏幕就永远停住。解冻时重新计数，
        # 显示桥没了马上拉起来（不等看门狗的下一轮）
        rm -f $W/epd.restarts $W/input.restarts $W/bt.restarts $W/vdmemd.restarts $W/vdkaf.restarts
        [ -x "$VD/bin/veradroid-epd" ] && ! alive $W/epd.pid && { t "thaw: display bridge was gone, starting it"; display_start
_epd_mt=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null)
if [ "${CPU_CORES:-1}" -gt 1 ] 2>/dev/null && [ "${_epd_mt:-0}" -ge 650000 ] 2>/dev/null && [ -f "$W/epd.pid" ] && command -v chrt >/dev/null 2>&1; then
    _epd_p=$(cat "$W/epd.pid" 2>/dev/null)
    [ -n "$_epd_p" ] && chrt -f -p 25 "$_epd_p" >/dev/null 2>&1 && t "[rt] veradroid-epd (pid $_epd_p) set to SCHED_FIFO 25" || true
fi; }
        type lock_reset_check >/dev/null 2>&1 && { lock_reset_check; lock_request; }
        # 顶部留白（#388）：冻结前复原了，趁显示桥还挡着（ctl/sleep）让回去，微信读书的重排看不到（appprof.sh）
        type appprof_topgap_thaw >/dev/null 2>&1 && appprof_topgap_thaw
        rm -f $W/frozen
        perf_mark "thaw: display/lock/topgap done"
        # 解冻以后马上放开显示桥、整屏闪刷一次（同完整版 2.0.144）。以前固定等 1 秒再 REDRAW：这 1 秒全算在“再进 Android”里，
        # 共享缓冲 $X/fb 里本来就是冻结前的最后一帧（微信读书那一页），不用等它重画。闪刷（FULL）而不是 REDRAW：从 Kindle 书库 /
        # “正在恢复”直接换到 Android 的画面，不闪会留残影。顶部留白刚让回去（topgap.cur 非空）时照旧等 1 秒，重排不让人看到。
        _thd=0; [ -s $W/topgap.cur ] && _thd=1
        ( [ $_thd = 1 ] && sleep 1; rm -f $X/ctl/sleep; epd_send FULL || { sleep 1; epd_send FULL; }; perf_mark "thaw: display released (FULL)" ) &
        start_helpers
        perf_mark "thaw: start_helpers done"
        type cpu_gov_tune_on >/dev/null 2>&1 && cpu_gov_tune_on 2>/dev/null || true
        # 冻结期间 Kindle 上改了时区 / 12、24 小时制：告诉 Android（tz.sh，没变就什么都不做）
        ( sleep 3; tz_sync_live; time_format_apply ) </dev/null >>$LOG 2>&1 &
        type net_heal_kick >/dev/null 2>&1 && net_heal_kick thaw   # 冻着的时候 Kindle 的网络可能变了（network.sh）
        # 从默认入口（home）恢复：默认留在冻结前的界面，不再把人带回桌面（#96）；THAW_HOME=1 时照旧回桌面
        if [ "$APP" = home ] && [ "${THAW_HOME:-0}" != 1 ]; then
            THAW_STAY=1; _thp=$(cat $W/appprof.pkg 2>/dev/null)
            [ -n "$_thp" ] && type appprof_fg >/dev/null 2>&1 && appprof_fg "$_thp"
            t "thaw: staying in ${_thp:-the app that was in front} (THAW_HOME=0)"
        fi
        perf_mark "thaw: net/appprof done"
        t "thawed"
        tm_up2ms "$VD_T0"; tm_log thaw "$TM_MS" "${VD_THK:-normal} app=$(cat $W/appprof.pkg 2>/dev/null)"   # 点入口 -> 恢复完（timing.log，S9）
        # 插电空闲自动息屏（sleep_charge_idle_tick）的计时从这里重新算：以前只在屏保唤醒时写，从 Kindle 回来（在 Kindle 里看书超过
        # 空闲时长）20 秒内就被模拟电源键息屏（2026-12-07 审计）
        date +%s > "$W/wake.t" 2>/dev/null || true
    fi
    # Android 活着、没冻结，Kindle 界面却没有暂停（$FWD/paused 不在）：只可能是上一次退出 / 启动互相踩了（旧版本里 stop.sh 还没跑完
    # 就又点了启动），Android 在 Kindle 界面后面空转，显示通道多半已经被清掉。以前这里只是 open_app 然后退出——屏幕上什么都不发生，
    # 用户怎么点“启动”都没反应（kt6-517104 模拟器复现）。这种状态下整个重来：先完整停掉，再往下走冷启动。
    if [ ! -f $W/frozen ] && ! framework_paused && [ ! -d $W/starting ] && [ ! -d $W/thawing ]; then
        t "android (pid $P) is running but the kindle ui is in front: inconsistent state, restarting cleanly"
        splash "VeraDroid 上次没有退出干净，正在重新启动…" 36 || eips 1 2 "VeraDroid: restarting cleanly" >/dev/null 2>&1
        exec >>/tmp/veradroid-mini-stop.log 2>&1          # 自己开着系统盘上的日志的话，stop.sh 卸不掉系统盘
        sh $VD/boot/stop.sh >/dev/null 2>&1
        storage_mount; log_reopen
        t "restart after inconsistent state: stopped, starting again"
    else
    [ -n "$THAW_STAY" ] || open_app
    vd_slog "android already running (pid $P): opened $APP"
    exit 0
    fi
fi
}
vd_resume

# 同一时间只允许一个启动流程。从这里到写出 $W/pid 要十几秒（慢机型更久）：这期间再点一次“启动”，
# 第二个实例会判定“没在跑”，用 stop.sh --stale 杀掉正在启动的第一个，两个 Android 抢同一个 binder，
# servicemanager 注册失败、反复重启（PW3 模拟器实测）。mkdir 是原子的；持有者已经不在了就当残留接管。
# 安装在替换文件时被打断（见 bootstrap.sh 的 install_recover）：能回退就回到安装前那一版，然后用那一版重新启动
# 根目录里老版本留下的日志 / 标记 / 备份搬进 veradroid/（tidy.sh；很快，重复跑没有副作用）。要在下面看安装标记之前
type vd_root_tidy >/dev/null 2>&1 && vd_root_tidy
if [ -f /mnt/base-us/veradroid-mini/state/install.incomplete ] && [ -z "$VD_RECOVERED" ]; then
    st=$(cat /mnt/base-us/veradroid-mini/state/install.incomplete 2>/dev/null)
    if [ -n "$st" ] && [ -d "$SYS/host.bak.$st" ] && [ -d "$SYS/rootfs.bak.$st" ] && ! grep -q " $SYS/rootfs" /proc/mounts; then
        t "interrupted install $st: rolling back to the previous version"
        # 程序目录里的 logs / state / backup 不跟着挪（vd_prog_move）；host.bak 若是老安装器整个挪过去的，里面的日志和备份搬回来
        vd_prog_move "$VD" "$SYS/host.failed.$st" && vd_prog_move "$SYS/host.bak.$st" "$VD" && { vd_data_rescue "$SYS/host.bak.$st"; rm -rf "$SYS/host.bak.$st"; } && { [ ! -e "$SYS/rootfs" ] || mv "$SYS/rootfs" "$SYS/rootfs.failed.$st"; } && mv "$SYS/rootfs.bak.$st" "$SYS/rootfs" && rm -f /mnt/base-us/veradroid-mini/state/install.incomplete
        VD_RECOVERED=1 exec sh "$VD/boot/veradroid.sh" "$@"
    fi
    t "interrupted install ${st:-?}: cannot roll back, run the installer again"
    vd_notice "VeraDroid：上次安装没有完成，请重新运行安装脚本" "VeraDroid: the last install did not finish, run the installer again"; exit 1
fi
# 更新文件夹 veradroid-mini/update/：Mini 不从这里自动安装。这一段和 localupdate.sh 是从完整版照抄来的，认的是完整版的包，
# 说明文件也叫人放完整版的包；好在判断写错了从来没执行过，真执行会在 Mini 里装完整版（12-29 查 #752 时发现）。
# 放了完整版的包：改名、在屏幕上说清楚；放了 Mini 的整包：只提示一次怎么装（安装器会来这个文件夹找，不能改名）。
lu_full=; lu_mini=
for lu_f in "$VD"/update/veradroid-*-*.tar.gz "$VD"/update/VeraDroid-Offline*.zip; do
    [ -f "$lu_f" ] || continue
    case "${lu_f##*/}" in
    veradroid-mini-*) [ -f "$lu_f.told" ] || { lu_mini=${lu_f##*/}; : > "$lu_f.told"; } ;;
    *) lu_full=${lu_f##*/}; mv -f "$lu_f" "$lu_f.rejected" 2>/dev/null ;;
    esac
done
if [ -n "$lu_full$lu_mini" ]; then
    VN_TAG="LOCAL UPDATE NOT INSTALLED"
    if [ -n "$lu_full" ]; then lu_why="$lu_full 是完整版的安装包，Mini 用不了，没有安装"; else lu_why="$lu_mini 还没有安装"; fi
    vd_notice "$lu_why

离线更新 Mini：把 veradroid-mini-…tar.gz 放进 Kindle 根目录，
再点书库里的“VeraDroid Mini 安装”

接着启动现在的版本" "Update package not installed: open 'VeraDroid Mini Install' in the library instead. Starting the current version" 5
    VN_TAG=
fi
if ! mkdir $W/starting 2>/dev/null; then
    op=$(cat $W/starting/pid 2>/dev/null)
    if vd_lock_alive "$op"; then t "already starting (pid $op), ignored"; framework_paused || vd_notice "VeraDroid 正在启动，请稍候" "VeraDroid is starting, please wait" 5; exit 0; fi
    t "stale start lock (pid ${op:-?}), taking over"
fi
echo $$ > $W/starting/pid
trap 'rm -f $W/starting/pid; rmdir $W/starting 2>/dev/null' EXIT
# 上一次的 stop.sh 还没跑完：等它（最多 120 秒），否则它之后的清理会拆掉这一轮刚建好的东西
sp=$(cat /tmp/veradroid-mini-stop.pid 2>/dev/null); i=0
while [ -n "$sp" ] && [ "$sp" != "$$" ] && [ "$sp" != "$PPID" ] && kill -0 "$sp" 2>/dev/null && grep -q stop /proc/$sp/cmdline 2>/dev/null; do
    [ $i -eq 0 ] && { t "waiting for the previous stop.sh (pid $sp)"; splash "VeraDroid 正在退出上一次运行，退出完会自动启动…" 36 || eips 1 2 "VeraDroid: finishing the previous run, will start right after" >/dev/null 2>&1; }
    # 等的时候不能开着系统盘上的日志：那个 stop.sh 正要卸载系统盘，我们开着它就卸不掉（自检会报 loop-still-attached，kt6-517104 模拟器实测）
    [ $i -eq 0 ] && exec >>/tmp/veradroid-mini-stop.log 2>&1
    i=$((i+1)); [ $i -gt 120 ] && { t "previous stop.sh still running after 120 s: killing it"; kill -9 "$sp" 2>/dev/null; rm -f /tmp/veradroid-mini-stop.pid; break; }
    sleep 1
done
[ $i -gt 0 ] && { ws=$i; storage_mount; log_reopen; t "previous stop.sh finished after ${ws}s, starting"; }   # storage_mount 自己也用 i
# 上一次退出得干干净净（stale_clean，container.sh）：就在这个进程里判断、用掉 stop.clean，不再起 stop.sh 把它的库读一遍。不干净时照旧
if type stale_clean >/dev/null 2>&1 && stale_clean; then rm -f $W/stop.clean; t "stop --stale: nothing left from the previous run (checked in place)"
else sh $VD/boot/stop.sh --stale >/dev/null 2>&1; fi
# 在线更新的“下次冷启动生效”标记（mini-update.sh 写、do_exit 冻结时留着）：旧 Android 已经停掉，这次冷启动就用新版本，标记用掉
[ -f $W/update.pending ] && { rm -f $W/update.pending; t "online update: applied by this cold start (build $(cat $VD/build 2>/dev/null))"; }
rm -f $SYS/settings.app $W/appprof.pkg      # 上次运行时某个应用的显示参数：冷启动从桌面开始
storage_mount || {
    case "$SM_ERR" in
    short)  if [ "${SM_NEED:-0}" -gt 0 ]; then vd_notice "VeraDroid：系统盘文件缺了一截，修复还差 $SM_NEED MB 空间。请先在 Kindle 上删掉一些文件，再打开 VeraDroid" "VeraDroid: the system disk file is incomplete and repairing it needs $SM_NEED MB more free space. Delete some files on the Kindle, then open VeraDroid again"
            else vd_notice "VeraDroid：系统盘文件缺了一截，这次没修好。请重启 Kindle 后再试一次" "VeraDroid: the system disk file is incomplete and could not be repaired this time. Restart the Kindle, then try again"; fi ;;
    resize) vd_notice "VeraDroid：正在调整存储空间，还没完成。请过几分钟再打开" "VeraDroid: the storage size is still being changed. Please open it again in a few minutes" ;;
    mount)  vd_notice "VeraDroid：系统盘打不开，没能启动。请重启 Kindle 后再试；还是不行的话，请把日志发给我们" "VeraDroid: the system disk could not be opened. Restart the Kindle and try again; if it still fails, please send us the log" ;;
    *)      vd_notice "VeraDroid：系统盘还被上次运行占用，没能启动。请长按电源键重启 Kindle 后再试" "VeraDroid: the system image is still in use by the last run. Restart the Kindle (hold power), then try again" ;;
    esac
    exit 1
}
type sqsh_mount >/dev/null 2>&1 && sqsh_mount
# 开头已经读过一次设置：系统盘那时就挂着、读过的文件都没变（大小 / 修改时间）就不再读一遍（性能：settings_load 要起十几个进程）
[ -n "$_vd_slsig" ] && [ "$(settings_sig)" = "$_vd_slsig" ] || settings_load
# 256MB RAM / 2GB storage pre-check (KPW2 feedback #47): fail cleanly with a readable notice instead of freezing on icon screen
_pre_mt=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null)
_pre_df=$(df -Pm /mnt/base-us 2>/dev/null | awk 'NR==2{print $4; exit}')
# GitHub #65：以前 256 MB 机型只要用户分区剩余 < 280 MB 就拒绝启动，但交换文件建在系统盘（$SYS/vdswap.img）里，判的不是同一个盘；
# 而且 256 MB 机型现在默认不建交换文件。只在这次真的要建交换文件时看系统盘的剩余，不够就跳过交换文件（swapfile_on 自己也会跳过）照常启动。
_pre_sf=0; type swapfile_mb >/dev/null 2>&1 && _pre_sf=$(swapfile_mb 2>/dev/null || echo 0)
if [ "${_pre_mt:-0}" -gt 0 ] && [ "${_pre_mt:-0}" -lt 350000 ] 2>/dev/null && [ "${_pre_sf:-0}" -gt 0 ] 2>/dev/null && [ ! -f "$SYS/vdswap.img" ]; then
    _pre_sdf=$(df -Pm "$SYS" 2>/dev/null | awk 'NR==2{print $4; exit}')
    if [ "${_pre_sdf:-999}" -lt $((_pre_sf + 24)) ] 2>/dev/null; then
        t "256MB device: only ${_pre_sdf}MB free on $SYS for a ${_pre_sf}MB swapfile (/mnt/base-us ${_pre_df}MB): starting with zram only"
    fi
fi
# Mini v0.3.0 Parallel Page-Cache Prefetcher: only run on >=650MB RAM devices (PW6/Colorsoft/Scribe);
# on 512MB Kindles (KPW3/KT5/PW5), prefetching 48MB during cold boot pegs CPU/eMMC and causes zram thrashing.
if [ -x "$VD/bin/vdprefetch" ]; then
    _pf_mt=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null)
    if [ "${_pf_mt:-0}" -ge 650000 ] 2>/dev/null; then
        _pf_mb=112
        _pf_mlock=0; [ "${_pf_mt:-0}" -ge 900000 ] 2>/dev/null && _pf_mlock=12
        _pf_old=$(cat $W/vdprefetch.pid 2>/dev/null); [ -n "$_pf_old" ] && kill "$_pf_old" 2>/dev/null; rm -f $W/vdprefetch.pid
        (
            _pf_list=""
            # ANR 补丁版 services（container.sh 的 anrfix_prepare）开机时绑上去的是 $SYS/anrfix 里那份：预读它，不读镜像里用不到的原文件
            _pf_svc=$R/system/framework/oat/arm/services.odex
            [ "${ANR_FIX:-1}" != 0 ] && [ -s "$SYS/anrfix/ready" ] && [ -s "$SYS/anrfix/services.odex" ] && _pf_svc=$SYS/anrfix/services.odex
            for _pf_f in \
                "$R/system/lib/libart.so" \
                "$R/system/framework/arm/boot-framework.oat" \
                "$R/system/framework/arm/boot.art" \
                "$R/system/framework/arm/boot.oat" \
                "$_pf_svc" \
                "$R/system/lib/libandroid_runtime.so" \
                "$R/system/lib/libskia.so" \
                "$R/system/lib/libhwui.so" \
                "$R/system/lib/libsurfaceflinger.so" \
                "$R/system/lib/libinputflinger.so" \
                "$SYS"/data/app/"${SINGLE_APP:-com.tencent.weread.eink}"-*/oat/arm*/base.odex \
                "$SYS"/data/app/"${SINGLE_APP:-com.tencent.weread.eink}"-*/base.apk \
                "$SYS"/data/app/"${SINGLE_APP:-com.tencent.weread.eink}"-*/lib/arm*/*.so; do
                [ -f "$_pf_f" ] && _pf_list="$_pf_list $_pf_f"
            done
            if [ -n "$_pf_list" ]; then
                if [ "$_pf_mlock" -gt 0 ]; then
                    "$VD/bin/vdprefetch" -m "$_pf_mb" -f 48 --mlock-mb "$_pf_mlock" --pidfile "$W/vdprefetch.pid" $_pf_list
                else
                    "$VD/bin/vdprefetch" -m "$_pf_mb" -f 48 $_pf_list
                fi
            fi
        ) </dev/null >>"$LOG" 2>&1 &
    fi
fi
if [ "${APP:-home}" = "home" ] && [ -n "${SINGLE_APP:-}" ] && [ "$SINGLE_APP" != "none" ]; then APP=$SINGLE_APP; fi
# Pre-mount WeRead telemetry/log/code_cache tmpfs BEFORE Android init (2nd+ boot) so zero cold-boot log writes hit slow eMMC
if [ "${SINGLE_APP:-}" = "com.tencent.weread.eink" ] && [ -d "$SYS/data/data/com.tencent.weread.eink" ] && [ ! -L "$SYS/data/data/com.tencent.weread.eink" ]; then
    _wx_root="$SYS/data/data/com.tencent.weread.eink"
    _wx_mounted=""
    for _wx_spec in files/xlog:8m files/tlog:2m files/bugly:2m files/beacon:2m files/mars:2m; do
        _wx_rel=${_wx_spec%%:*}; _wx_sz=${_wx_spec#*:}
        _wx_d="$_wx_root/$_wx_rel"
        [ -d "$_wx_d" ] && [ ! -L "$_wx_d" ] || continue
        grep -q " $_wx_d tmpfs " /proc/mounts 2>/dev/null && continue
        _wx_ug=$(stat -c '%u:%g' "$_wx_d" 2>/dev/null)
        _wx_u=${_wx_ug%%:*}; _wx_g=${_wx_ug#*:}
        case "$_wx_u:$_wx_g" in
            [0-9]*:[0-9]*)
                case "$_wx_u$_wx_g" in *[!0-9]*) ;; *)
                    mount -t tmpfs -o "size=$_wx_sz,mode=0700,uid=$_wx_u,gid=$_wx_g" tmpfs "$_wx_d" 2>/dev/null &&
                        _wx_mounted="${_wx_mounted:+$_wx_mounted }$_wx_rel($_wx_sz)" || true ;;
                esac ;;
        esac
    done
    [ -n "$_wx_mounted" ] && t "[turbo] pre-mounted WeRead tmpfs: $_wx_mounted"
    type weread_cache_guard >/dev/null 2>&1 && weread_cache_guard || true
fi
# 开机全程（到微信读书确认起来、after_boot 的 single_app_boot）CPU 跑满。$W/boot.boost 告诉 sleep.sh：开机中“屏幕亮着”
# 的事件别把调速器还原（以前容器一起来，sleep_watch 收到第一个 active 就 cpu_gov_restore，开机加速只覆盖了宿主准备那十几秒）
type cpu_gov_set >/dev/null 2>&1 && cpu_gov_set performance 2>/dev/null && cut -d' ' -f1 /proc/uptime > $W/boot.boost || true
# 没有 binder、也没有这个内核的模块：Kindle 界面还没动，直接提示后退出（以前要等 20 多秒容器失败，屏幕上没有任何说明）
if ! kmod_binder_possible; then
    type cpu_gov_restore >/dev/null 2>&1 && cpu_gov_restore 2>/dev/null || true
    t "no binder: kernel $(uname -r) $(uname -v) has none and no module set matches; not starting"
    vd_notice "VeraDroid：这台 Kindle 的内核（$(uname -r)）还没有对应的 binder 模块，没有启动，Kindle 不受影响。请在 Mini 里检查更新；更新后仍这样，请上传诊断" \
        "VeraDroid: no binder module for kernel $(uname -r) yet, not started. Check for updates"
    exit 1
fi
# Overlap kmod_load with framework_stop to shave ~1-2s off cold boot
_kmod_pid=""
( kmod_load ) & _kmod_pid=$!
[ -d $R ] && [ -e $R/init -o -f $R/.demo ] || { wait "$_kmod_pid" 2>/dev/null || true; type cpu_gov_restore >/dev/null 2>&1 && cpu_gov_restore 2>/dev/null || true; t "no system image at $R"; vd_notice "VeraDroid：找不到系统文件，请重新运行安装脚本" "VeraDroid: system files missing, run the installer again"; exit 1; }
# 只在模拟器上验证过的机型：独立的看护进程（开机超时 / 启动脚本中途死掉时自己回到 Kindle）+ 开机后自检（tester.sh）
test_begin
FRAMEWORK_AFTER_SAVE='splash_bg 正在准备 3'     # 开机画面在后台画（splash.sh splash_bg），停服务、显示桥、触摸不再等它
framework_stop || { wait "$_kmod_pid" 2>/dev/null || true; type cpu_gov_restore >/dev/null 2>&1 && cpu_gov_restore 2>/dev/null || true; t "cannot pause kindle ui"; vd_notice "VeraDroid：没能暂停 Kindle 界面，没有启动" "VeraDroid: could not pause the Kindle UI, not started"; exit 1; }
FRAMEWORK_AFTER_SAVE=      # 只给这一次冷启动用：之后起的命令监听 / 看门狗不要继承它（#417，同完整版 #403）
type host_amazon_pause >/dev/null 2>&1 && host_amazon_pause || true
wait "$_kmod_pid" 2>/dev/null || true
# 模块有、但没加载上（insmod 失败，例如内存里还留着别的 binder）：回 Kindle 并说明，不用等容器失败
kmod_binder_ready || { t "binder module did not load: back to Kindle"; log_release; sh $VD/boot/stop.sh >/dev/null 2>&1
    vd_notice "VeraDroid：binder 模块没能加载，已回到 Kindle。请重启 Kindle 后再试；仍不行请上传诊断" "VeraDroid: the binder module did not load, back to Kindle. Restart the Kindle and try again"; exit 1; }
[ -f $W/splash.pid ] || splash_update 12     # Kindle 界面本来就停着（重启 Android）：没有后台画面，这里画
splash_after_stop &
[ -x "$FBINK" ] || { t "no fbink; continuing with framebuffer/eips fallback"; FBINK=; }
display_prepare
type mini_preinstall_apk_pending >/dev/null 2>&1 && mini_preinstall_apk_pending && mini_installing_flag_set
touch $X/ctl/sleep       # 开机画面期间，显示桥不画 Android 的帧（开机完成后 splash_end 放开）
rm -f $W/epd.restarts $W/input.restarts $W/bt.restarts $W/vdmemd.restarts $W/vdkaf.restarts   # watchdog.sh：这些“最多重启 N 次”的计数按每次开机算。
# $W 是内存盘，Kindle 不重启它就一直在：以前 bt / vdmemd / vdkaf 这三个只增不清，累计用完上限以后再也不会被拉起（#568 的 vdkaf 就是这样）
display_start
# Keep veradroid-epd at CFS normal on <=512MB / single-core Kindles so WeRead UI is never starved by RT preemption
_epd_mt=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null)
if [ "${CPU_CORES:-1}" -gt 1 ] 2>/dev/null && [ "${_epd_mt:-0}" -ge 650000 ] 2>/dev/null && [ -f "$W/epd.pid" ] && command -v chrt >/dev/null 2>&1; then
    _epd_p=$(cat "$W/epd.pid" 2>/dev/null)
    [ -n "$_epd_p" ] && chrt -f -p 25 "$_epd_p" >/dev/null 2>&1 && t "[rt] veradroid-epd (pid $_epd_p) set to SCHED_FIFO 25" || true
fi
settings_publish
type appprof_publish >/dev/null 2>&1 && appprof_publish   # 每个应用的显示设置：合并表给桌面看（/dev/kfb/appprof）
type appdpi_mark >/dev/null 2>&1 && appdpi_mark         # 面板“显示大小”：微信读书这次按现在的设置启动（appprof.sh appdpi_*）
# 上次运行留在系统设置里的强制显示密度（多看在前台时换的，appprof.sh）：容器起来之前抹掉，开机一律是默认密度
type appprof_density_boot >/dev/null 2>&1 && appprof_density_boot
touch_setup
# 找不到触摸屏就不要继续：Android 起来也操作不了，而 Kindle 界面已经停了。恢复 Kindle 界面后退出。
INPUT_DEFER_WAIT=1   # 触摸前端先起着，等它建好虚拟设备放到容器启动前（input.sh input_touch_wait）
input_start || { t "no usable touch screen: stopping"; log_release; sh $VD/boot/stop.sh >/dev/null 2>&1; vd_notice "VeraDroid：找不到触摸屏，没有启动" "VeraDroid: no usable touch screen, not started"; exit 1; }
INPUT_DEFER_WAIT=
echo "androidboot.hardware=kindle androidboot.zygote=zygote32" > $W/cmdline
# 没有 net 命名空间：系统和 Kindle 共用网络，让 netd / 以太网服务进 hostnet 模式（只读、不改 Kindle 的网络）
hostns && echo "androidboot.hardware=kindle androidboot.zygote=zygote32 androidboot.vdhostnet=1" > $W/cmdline
# 时区跟 Kindle 一致：init 开机时从 /data/property/persist.sys.timezone 读。按 Kindle 时区文件里的规则找真实的时区名
# （夏令时、+05:30 这类非整点都对），找不到才按当前偏移（tz.sh）
tz_prepare
zram_on
slim_apply
type slim_bootart_guard >/dev/null 2>&1 && slim_bootart_guard
su_hide
props_apply
readahead_on
loopdio_on
net_setup
netd_hostnet_fix   # chroot（老机型全是）：换上不会在 wlan0 断开时卡死的 netd（network.sh）
resolv_opt_setup
boot_mark_setup    # 开机完成时容器的 init 写 $X/ctl/booted（bootwatch.sh）：boot_watch / after_boot 看文件就知道，不用每轮进容器 getprop
type boot_heal_pre >/dev/null 2>&1 && boot_heal_pre   # 上一轮开机卡住：只清包管理缓存（bootwatch.sh）
type media_prepare >/dev/null 2>&1 && media_prepare   # 用户在存储页点过“书和媒体放在 Kindle 空间”的开关：容器起来之前（Android 没在运行）搬文件，先拷贝核对、再删原件（media.sh）
type ensure_installd_dirs >/dev/null 2>&1 && ensure_installd_dirs   # Pre-create /data/misc/profiles/{cur/0,ref} before PackageManagerService reconcileAppsData
[ -n "$INPUT_WAIT_PENDING" ] && input_touch_wait   # 容器要用 KFB_TOUCH / KFB_KEYS_VIRT
container_start || { log_release; sh $VD/boot/stop.sh >/dev/null 2>&1; vd_notice "VeraDroid：系统没能启动（容器起不来），已回到 Kindle" "VeraDroid: Android could not be started, back to Kindle"; exit 1; }
# 系统字体（#424）：上面那次 settings_publish 在 sysfont_prepare 之前，SYSTEM_FONT_LIVE 还是上一次开机的；用了 / 刚停用系统字体时再发一次，面板才知道生效了没有
if [ -n "$SYSTEM_FONT" ] || [ -d $W/sysfont ] || grep -q '^SYSTEM_FONT_LIVE=.' $X/settings 2>/dev/null; then settings_publish; fi
bat_baseline       # 电量统计起点（energy.sh）
net_start
echo "$APP" > $X/ctl/app
splash_wait        # 后台的开机画面画完（splash_bg）再画进度条：两个 fbink 同时画同一块会花屏
splash_update 20
dedup_start
boot_watch &
echo $! > $W/boot.pid
start_helpers
# Diagnostics are opt-in: continuous logcat made the first boot feel frozen.
[ -f /mnt/base-us/veradroid-mini/debugboot ] && { diagboot & echo $! > $W/diagboot.pid; }
# Whole-image auto updater (disabled by default in VeraDroid Mini; set AUTO_UPDATE=1 in mini-config.conf to enable)
[ "${AUTO_UPDATE:-0}" = "1" ] && [ -x "$VD/boot/lib/auto-update.sh" ] && cp "$VD/boot/lib/auto-update.sh" "$W/auto-update.sh.tmp" 2>/dev/null && mv -f "$W/auto-update.sh.tmp" "$W/auto-update.sh" && ( cd / && exec setsid sh $W/auto-update.sh ) </dev/null >/dev/null 2>&1 &
after_boot &
echo $! > $W/afterboot.pid    # legacy：stop.sh 要能停掉它（见 stop.sh）
t "started"
vd_slog "started (container up, android booting)"
exit 0
}
