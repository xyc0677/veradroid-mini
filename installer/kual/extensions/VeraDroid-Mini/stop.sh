#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# KUAL 菜单“完全退出 VeraDroid Mini”（R62 / 反馈 #462：返回 Kindle 默认是冻结，Android 和系统盘一直留着；
# 忘了在 Mini 里点“切换到 USB 传输”就插电脑，老固件上整个用户存储被交给电脑，系统盘卸不干净）。
# 走和 Android 里“完全退出”、冻结时插电脑（S24）同一套停止：$VD/boot/stop.sh（结束还在启动的 veradroid.sh、解冻再杀容器、
# 关系统盘上的交换文件（S22）、卸系统盘、摘 loop、按住过的 volumd 放开、恢复 Kindle 界面）。运行中、冻结中都能用；
# 没在运行就只提示一句，不挂系统盘、不跑 stop.sh。做完用 Kindle 原生提示（FBInk 中文，没有就 eips 英文）告诉用户能不能插电脑。
# 不删任何东西，不联网。
#  - 停止在 tmpfs 里跑（stop.sh 和本脚本都拷到 /tmp）：不能开着 /mnt/us 或 /mnt/base-us 上的脚本，不然插 USB 时 volumd 卸不掉用户存储；
#    提示用的 fbink / 字体也先拷到 /tmp（$VD/bin 在 /mnt/base-us 上）。
#  - 连点 / 重复点：锁目录 $T（记着干活进程的 pid 和启动时刻），活着就只提示“正在退出”，不再起第二个。
#  - 正在回 Kindle（do_exit 拿着 $W/exiting）或别处已经在跑 stop.sh（应用里的“完全退出”、冻结时插电脑）：先等它做完再看还剩什么。
trap '' PIPE HUP
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH

# 每点一次记几行（同 start.sh，#411）：USB 盘根目录的 veradroid-mini-kual.log，写不了退到 /tmp。只记时间、哪一步，不记序列号
VD_KUAL_LOG=${VD_KUAL_LOG:-/mnt/us/veradroid-mini-kual.log}
kual_log() {
    { printf '%s %s[%s] uid=%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "${0##*/}" "$$" "$(id -u 2>/dev/null)" "$*" >> "$VD_KUAL_LOG"; } 2>/dev/null \
        || { printf '%s %s[%s] uid=%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "${0##*/}" "$$" "$(id -u 2>/dev/null)" "$*" >> /tmp/veradroid-mini-kual.log; } 2>/dev/null || true
}

W=${VD_STOP_W:-/dev/shm/veradroid-mini}                  # 运行时状态（common.sh 的 $W）
SYS=/mnt/base-us/system/veradroid-mini                   # 系统盘挂载点（common.sh 的 $SYS）
T=${VD_STOP_T:-/tmp/veradroid-mini-kual-stop}            # 本菜单项的锁目录和 tmpfs 工作目录
MNT=${VD_STOP_MOUNTS:-/proc/mounts}; SB=${VD_STOP_SYSBLOCK:-/sys/block}   # 测试用（tests/kual_stop_test.sh）
PIDF=${VD_STOP_PIDF:-/tmp/veradroid-mini-stop.pid}       # 正在跑的完整 stop.sh（stop.sh 自己写）
NOTICE_S=${VD_STOP_NOTICE_S:-10}                         # 结果提示补画多久（Kindle 界面重新起来会盖掉）

alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }
st_time() { awk '{print $22}' /proc/$1/stat 2>/dev/null; }
# 锁里记的 “pid 启动时刻” 还是同一个活着的进程（pid 号会被重新分配：只看 kill -0 会把别的进程当成还在退出）
lk_alive() {
    set -- $(cat "$T/pid" 2>/dev/null)
    alive "$1" || return 1
    [ -z "$2" ] && return 0
    [ "$(st_time "$1")" = "$2" ]
}
lk_mine() { set -- $(cat "$T/pid" 2>/dev/null); [ "$1" = "$$" ]; }
# 系统盘还挂着 / 镜像还在 loop 上（common.sh storage_held）
held() {
    grep -q " $SYS " "$MNT" 2>/dev/null && return 0
    for b in $SB/loop*/loop/backing_file; do
        case "$(cat "$b" 2>/dev/null)" in *veradroid-mini-sys.img) return 0 ;; esac
    done
    return 1
}
# frozen / running / starting / leftover（没在跑但系统盘还挂着）/ none
vd_state() {
    [ -f "$W/frozen" ] && { echo frozen; return 0; }
    alive "$(cat "$W/pid" 2>/dev/null)" && { echo running; return 0; }
    alive "$(cat "$W/starting/pid" 2>/dev/null)" && { echo starting; return 0; }
    alive "$(cat "$W/watchdog.pid" 2>/dev/null)" && { echo running; return 0; }
    held && { echo leftover; return 0; }
    echo none
}

FB=; KF=
# 提示（同 common.sh vd_notice：FBInk 写中文，不行就 eips 写英文）。中文 英文1 [英文2]
say() {
    if [ -n "$FB" ] && "$FB" -q -c -m -M -t regular="$KF",px=36 "$1

日志 log: veradroid-mini-kual.log" >/dev/null 2>&1; then return 0; fi
    command -v eips >/dev/null 2>&1 || return 0
    eips -c >/dev/null 2>&1
    eips 1 3 "$2" >/dev/null 2>&1
    [ -n "$3" ] && eips 1 5 "$3" >/dev/null 2>&1
    eips 1 8 "log: veradroid-mini-kual.log" >/dev/null 2>&1
    return 0
}
# 找一个能跑的 FBInk（同 common.sh fbink_probe）和中文字体，拷进 $T：停止以后再从 /mnt/base-us 上跑就又开着用户存储了
notice_prep() {
    _np_mtk=
    case "$(cat /sys/class/graphics/fb0/name 2>/dev/null)" in hwtcon*) _np_mtk="$VD/bin/fbink-mtk" ;; esac
    for _np_f in $_np_mtk "$VD/bin/fbink" /mnt/us/koreader/fbink /mnt/us/libkh/bin/fbink "$(command -v fbink 2>/dev/null)"; do
        [ -n "$_np_f" ] && [ -x "$_np_f" ] || continue
        "$_np_f" -e >/dev/null 2>&1 || continue
        if cp -f "$_np_f" "$T/fbink" 2>/dev/null && chmod 755 "$T/fbink" 2>/dev/null && "$T/fbink" -e >/dev/null 2>&1; then FB=$T/fbink; else FB=$_np_f; fi
        break
    done
    for _np_f in /usr/java/lib/fonts/STHeitiMedium.ttf "$VD/fonts/DroidSansFallback.ttf" /system/fonts/DroidSansFallback.ttf; do
        [ -f "$_np_f" ] || continue
        case "$_np_f" in /mnt/*) cp -f "$_np_f" "$T/font.ttf" 2>/dev/null && _np_f=$T/font.ttf ;; esac
        KF=$_np_f; break
    done
    [ -n "$KF" ] || KF=/usr/java/lib/fonts/STHeitiMedium.ttf
}
# 结果提示：Kindle 界面刚恢复时会盖掉，隔几秒补画（同 vd_notice）
say_hold() {
    _sh_i=0
    while :; do
        say "$@"
        [ $_sh_i -ge "$NOTICE_S" ] && break
        sleep 4; _sh_i=$((_sh_i + 4))
    done
}

# ---------------- 干活的进程（tmpfs 里的副本，前台那一下已经拿到锁）----------------
if [ "$1" = "--worker" ]; then
    cd / 2>/dev/null
    echo "$$ $(st_time $$)" > "$T/pid"
    st0=$2
    kual_log "worker: state at tap=$st0"
    notice_prep
    # 正在回 Kindle（do_exit 还拿着 exiting 锁）：等它做完（最多 90 秒，同 veradroid.sh），不然两边一起停 / 起 Kindle 界面
    waited=; xp=$(cat "$W/exiting/pid" 2>/dev/null); i=0
    case "$xp" in ''|*[!0-9]*) xp= ;; esac
    if [ -n "$xp" ] && alive "$xp" && grep -q "veradroid.sh" /proc/$xp/cmdline 2>/dev/null; then
        say "VeraDroid Mini 正在回到 Kindle，做完就完全退出，请稍候" "VeraDroid Mini is returning to Kindle," "it will stop completely afterwards."
        while [ $i -lt 180 ] && alive "$xp" && grep -q "veradroid.sh" /proc/$xp/cmdline 2>/dev/null; do usleep 500000 2>/dev/null || sleep 1; i=$((i + 1)); done
        waited=1; kual_log "worker: waited for the return to Kindle (pid $xp) about $((i / 2)) s"
    fi
    # 别处已经在跑完整的 stop.sh（应用里点了完全退出、冻结时插了电脑）：等它做完（最多 3 分钟）再看还剩什么
    sp=$(cat "$PIDF" 2>/dev/null); i=0
    case "$sp" in ''|*[!0-9]*) sp= ;; esac
    if [ -n "$sp" ] && alive "$sp"; then
        say "VeraDroid Mini 正在退出，请稍候，先别插电脑" "VeraDroid Mini is stopping, please wait." "Do not connect USB yet."
        while [ $i -lt 360 ] && alive "$sp"; do usleep 500000 2>/dev/null || sleep 1; i=$((i + 1)); done
        waited=1; kual_log "worker: waited for a running stop.sh (pid $sp) about $((i / 2)) s"
    fi
    st=$(vd_state)
    if [ "$st" != none ]; then
        say "正在完全退出 VeraDroid Mini…

请稍候，先别插电脑" "Stopping VeraDroid Mini completely..." "Please wait, do not connect USB yet."
        if cp -f "$VD/boot/stop.sh" "$T/stop.sh" 2>/dev/null; then sf=$T/stop.sh; else sf=$VD/boot/stop.sh; fi
        # 开机以来没起过 Mini、只剩系统盘挂着（leftover）时 $W 不存在：stop.sh 里 `: > $W/compile.quit` 这种对特殊内建的重定向失败，
        # busybox ash 会直接退出整个脚本，后面的卸系统盘都不做（kv-5136 模拟器实测 rc=1、系统盘还挂着）。先把目录建好
        mkdir -p "$W" 2>/dev/null
        kual_log "worker: state=$st, running $VD/boot/stop.sh (copy $sf)"
        VD=$VD VD_STOP_REASON="kual: full stop ($st)" sh "$sf" </dev/null >/dev/null 2>&1; rc=$?
        kual_log "worker: stop.sh rc=$rc"
    fi
    if held; then
        kual_log "worker: system image still held after stop: mounts=$(grep -c " $SYS" "$MNT" 2>/dev/null) state=$(vd_state)"
        say_hold "VeraDroid Mini 已退出，但系统盘还没放开

插电脑前请先长按电源键重启 Kindle" "VeraDroid Mini stopped, but its disk is still in use." "Restart the Kindle before connecting USB."
    elif [ "$st0" = none ] && [ "$st" = none ] && [ -z "$waited" ]; then
        kual_log "worker: not running, nothing to do"
        say_hold "VeraDroid Mini 没有在运行

不用退出，可以直接插电脑" "VeraDroid Mini is not running." "Safe to connect to a computer."
    else
        kual_log "worker: fully stopped, system image released"
        say_hold "VeraDroid Mini 已完全退出

可以放心插电脑" "VeraDroid Mini has stopped completely." "Safe to connect to a computer now."
    fi
    lk_mine && rm -rf "$T"
    exit 0
fi

# ---------------- KUAL 点下去的那一下 ----------------
[ -f "$VD_KUAL_LOG" ] && [ "$(wc -c < "$VD_KUAL_LOG")" -gt 65536 ] 2>/dev/null \
    && { tail -n 300 "$VD_KUAL_LOG" > "$VD_KUAL_LOG.t" && mv -f "$VD_KUAL_LOG.t" "$VD_KUAL_LOG"; } 2>/dev/null
kual_log "tap: args='$*' self=$0 pwd=$(pwd 2>/dev/null) kernel=$(uname -r 2>/dev/null) fw='$(head -n 1 /etc/prettyversion.txt 2>/dev/null)' su_env=${VD_MINI_SU:-}"

# 不是 root：找一个真能给 root 的 su 重跑一次（同 start.sh）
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

VD=${VD:-/mnt/base-us/veradroid-mini}
[ -f "$VD/boot/stop.sh" ] || VD=/mnt/us/veradroid-mini
if [ ! -f "$VD/boot/stop.sh" ]; then
    kual_log "not installed (no $VD/boot/stop.sh): exit 1"
    if command -v eips >/dev/null 2>&1; then
        eips -c >/dev/null 2>&1 || true
        eips 1 4 "VeraDroid Mini is not installed." >/dev/null 2>&1 || true
    fi
    sleep 5
    exit 1
fi

# 连点 / 重复点：锁目录。上一个还活着就只提示，不再起第二个
if ! mkdir "$T" 2>/dev/null; then
    if [ ! -s "$T/pid" ]; then sleep 2; fi           # 另一下刚建好目录、还没写 pid
    if lk_alive; then
        kual_log "already stopping (pid $(cut -d' ' -f1 "$T/pid" 2>/dev/null)): tap ignored"
        FB=; [ -x "$T/fbink" ] && FB=$T/fbink; KF=/usr/java/lib/fonts/STHeitiMedium.ttf; [ -f "$T/font.ttf" ] && KF=$T/font.ttf
        say "VeraDroid Mini 正在退出，请稍候" "VeraDroid Mini is already stopping," "please wait."
        exit 0
    fi
    kual_log "stale lock $T (pid '$(cat "$T/pid" 2>/dev/null)'): taking over"
    rm -rf "$T"
    mkdir "$T" 2>/dev/null || { kual_log "cannot create $T: exit 1"; exit 1; }
fi
echo "$$ $(st_time $$)" > "$T/pid"

st=$(vd_state)
kual_log "state=$st VD=$VD"
_self=$0; case "$_self" in /*) ;; *) _self="$(pwd)/$_self" ;; esac
if cp -f "$_self" "$T/worker.sh" 2>/dev/null; then wf=$T/worker.sh; else wf=$_self; fi
cd / 2>/dev/null
export VD W
if command -v setsid >/dev/null 2>&1; then
    setsid sh "$wf" --worker "$st" </dev/null >/dev/null 2>&1 &
else
    nohup sh "$wf" --worker "$st" </dev/null >/dev/null 2>&1 &
fi
# 等干活的进程把自己的 pid 写进锁（最多 3 秒），之后本进程退出，锁跟着它走
i=0
while [ $i -lt 30 ] && lk_mine; do usleep 100000 2>/dev/null || sleep 1; i=$((i + 1)); done
lk_mine && kual_log "worker did not take the lock within 3 s"
exit 0
