# SPDX-License-Identifier: GPL-3.0-or-later
# 插 USB 线（2026-11-19，用户：“安卓里面插上 usb 没反应，要退到 kindle 再接入”）。
# Android 在前台时 Kindle 管 USB 的 volumd 被 SIGSTOP、MTP 服务被停掉（framework.sh），电脑上什么都不出现——这是故意的：
# 不能让 Android 和电脑同时写用户存储（/mnt/us）。现在插线时在 Android 里问一句：
#   “已连接电脑：要切换到 USB 传输吗？（会退回 Kindle，拔线后可一键回到安卓）”  切换 / 不用 / 不再询问
#   切换 = 和“返回 Kindle”同一套（cmd usbswitch → usb_switch）：Android 先冻结 / 停掉，Kindle 界面、MTP、volumd 恢复以后
#   volumd 处理停着时攒下的插线事件，Kindle 进 USB 传输。新固件是 MTP（Android 冻结着，不写存储）；没有 MTP 的老固件是 USB 大容量
#   存储，volumd 要把整个用户存储卸下来交给电脑，系统盘和容器的挂载不能留着 → 这种固件上一律完全退出（stop.sh），不冻结。
#   拔线以后在书库点“VeraDroid 启动”回到安卓（冻结的几秒就回来）。
# 插线的信号：udev 的 /lib/udev/bin/notifyusb 在 USB 控制器 add / remove 时发 lipc 事件 com.lab126.hal usbPlugIn / usbPlugOut
# （PW6 / k49：11211000.usb；老机型：fsl-usb2-udc、ci_hdrc.0 等，同一个脚本）。udevd 不归我们停，Android 在前台时也照发。
# 充电器也会触发（PW6 的 bd71827 分不出电脑和充电器，枚举要 MTP 起来以后才有），所以文字里说“已连接电脑”，充电时点“不用”；
# 不想被问：“不再询问”或 设置 → 设备 → 插上 USB 线时询问（USB_ASK=0）。传书网页和 adb 是不离开安卓的替代办法，提示里也写上。
# 测试：tests/usb-switch-test.sh（假的 lipc-wait-event 送事件）；真机上 lipc-send-event com.lab126.hal usbPlugIn 模拟插线。

# 现在有没有插着线：任何 USB / Mains 类型的 power_supply 在线，或 extcon 的 USB=1。都读不到时按插着算（只靠事件）。
# 读小文件不起进程（看门狗一轮里七成的外部命令是 $(cat 小文件)，走查 12-25）。每个用到的文件自己带一份定义：有的库会被单独引用。
# fis <文件> <值>：文件第一行等于这个值（代替 [ "$(cat f 2>/dev/null)" = v ]）；rd <变量> <文件>：第一行读进变量，读不了时变量为空并返回 1。
fis() { _fi=; [ -r "$1" ] && { read -r _fi < "$1"; } 2>/dev/null; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] || return 1; { read -r "$1" < "$2"; } 2>/dev/null; return 0; }
usb_online() {
    uo_any=
    for uo_d in ${VD_TEST_PSY:-/sys/class/power_supply}/*; do
        [ -f "$uo_d/online" ] || continue
        rd _rdc "$uo_d/type"; case "$_rdc" in USB|USB_*|Mains) ;; *) continue ;; esac
        rd _rdc "$uo_d/type"; case "$_rdc" in USB_WET) continue ;; esac   # PW6 的进水检测（max20342_moisture），不是线
        uo_any=1
        fis "$uo_d/online" 1 && return 0
    done
    [ -n "$uo_any" ] && return 1
    return 0
}
usb_android_front() { [ ! -f $W/frozen ] && [ ! -f $W/saver_frozen ] && [ ! -f $W/idlefz ] && [ -f $W/booted ]; }
# 反馈 #394（完整版 PW5 2.10.137，Mini 同样的逻辑：“开着微信读书又插着电源线，按电源键锁不了屏”）：powerd 自己记着一个“USB 传输模式”（drive_mode_state），
# 收到 hal 的 usbConfigured（电脑枚举了 USB）时去问 volumd 的 disableMounting，答 0 就记成 3（传输中），只有 usbUnconfigured
# （拔线 / 电脑弹出）才改回 1。是 3 时电源键一概不理（powerd 日志 “pbigdm: Drive mode on. Ignoring power button”，屏保、休眠都不进）。
# 插着电脑时回到过 Kindle（volumd 醒着、传输没真正开起来，或者没弹出就点了 VeraDroid）再进安卓，这个 3 就一直留着，拔线才好。
# Android 在前台时 volumd 被 SIGSTOP、MTP 停着，根本不可能在传输：这时看到 2 / 3 就补发一个 usbUnconfigured 把它清掉
# （powerd 同时恢复传输时关掉的前光；volumd 醒来后按自己的状态处理，没在传输就什么也不做）。完整版 ff3024ab 移植。
usb_drive_heal() { # [原因]
    [ -f $W/frozen ] && return 0                        # 已经回到 Kindle：volumd 醒着，传输可能是真的
    _dh_v=$(pidof volumd 2>/dev/null); _dh_v=${_dh_v%% *}
    if [ -n "$_dh_v" ]; then
        case "$(sed -n 's/^State:[[:space:]]*\(.\).*/\1/p' /proc/$_dh_v/status 2>/dev/null)" in T|t) ;; *) return 0 ;; esac
    fi
    _dh_s=$(vd_timeout 5 lipc-get-prop com.lab126.powerd status 2>/dev/null | sed -n 's/^drive_mode_state:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1)
    case "$_dh_s" in 2|3) ;; *) return 0 ;; esac
    vd_timeout 5 lipc-send-event com.lab126.hal usbUnconfigured >/dev/null 2>&1 || { t "usb: powerd is in USB drive mode (drive_mode_state=$_dh_s) while Android is in front, could not clear it"; return 0; }
    t "usb: powerd was still in USB drive mode (drive_mode_state=$_dh_s${1:+, $1}) while Android is in front, so the power button was ignored: sent usbUnconfigured to clear it"
}
# 让桌面问（HostService 看 ctl/usb.ask）。空闲冻结着就等它醒（最多 10 分钟），中途拔了线就不问了。
usb_ask_cancel() {
    rd uap "$W/usb.ask.pid"
    if [ -n "$uap" ]; then
        for uac in $(pgrep -P "$uap" 2>/dev/null); do kill $uac 2>/dev/null; done
        kill "$uap" 2>/dev/null
    fi
    rm -f $W/usb.ask.pid
}
usb_ask() {
    _up=$$; read -r _up _ < /proc/self/stat 2>/dev/null || true
    grep -q '^USB_ASK=0$' $SYS/settings.conf 2>/dev/null && { t "usb: plugged in (USB_ASK=0, not asking)"; [ "$(cat $W/usb.ask.pid 2>/dev/null)" = "$_up" ] && rm -f $W/usb.ask.pid; return 0; }
    ua_i=0
    while ! usb_android_front; do
        if [ -f $W/frozen ] || [ -f $W/saver_frozen ]; then [ "$(cat $W/usb.ask.pid 2>/dev/null)" = "$_up" ] && rm -f $W/usb.ask.pid; return 0; fi          # 已经回到 Kindle 或屏保冻结：不轮询等待
        ua_i=$((ua_i + 1)); [ $ua_i -gt 300 ] && { [ "$(cat $W/usb.ask.pid 2>/dev/null)" = "$_up" ] && rm -f $W/usb.ask.pid; return 0; }
        sleep 2
    done
    # 等过（屏保 / 空闲冻结）才看线还在不在：刚插上的那一刻充电芯片可能还没报 online（事件是 USB 控制器先发的），
    # 那时候查会误判成“已拔掉”。拔线本身另有 usbPlugOut（usb_gone 收起提示）。
    if [ $ua_i -gt 0 ] && ! usb_online; then t "usb: plugged in and out again before Android was in front: not asking"; [ "$(cat $W/usb.ask.pid 2>/dev/null)" = "$_up" ] && rm -f $W/usb.ask.pid; return 0; fi
    mkdir -p $X/ctl 2>/dev/null
    echo "plug $(date +%s)" > "$X/ctl/usb.ask.tmp.$_up" 2>/dev/null && chmod 644 "$X/ctl/usb.ask.tmp.$_up" && mv -f "$X/ctl/usb.ask.tmp.$_up" $X/ctl/usb.ask
    [ "$(cat $W/usb.ask.pid 2>/dev/null)" = "$_up" ] && rm -f $W/usb.ask.pid
    t "usb: plugged in while Android is in front: asking whether to switch to USB transfer"
}
# 线拔了：桌面上还开着的提示收起来（ctl/usb.gone）
usb_gone() {
    usb_ask_cancel
    rm -f $X/ctl/usb.ask 2>/dev/null
    _ug=$$; read -r _ug _ < /proc/self/stat 2>/dev/null || true
    [ -d $X/ctl ] && : > "$X/ctl/usb.gone.tmp.$_ug" 2>/dev/null && chmod 644 "$X/ctl/usb.gone.tmp.$_ug" 2>/dev/null && mv -f "$X/ctl/usb.gone.tmp.$_ug" $X/ctl/usb.gone 2>/dev/null
    t "usb: unplugged"
}
usb_watch() {
    command -v lipc-wait-event >/dev/null 2>&1 || { t "usb: no lipc-wait-event, plug-in prompt off"; return 0; }
    me=$(exec sh -c 'echo $PPID')
    while kill -0 "$me" 2>/dev/null; do
        # 一次等一个事件（-s：最多 10 分钟，到点再订阅）。不用 -m 常驻：老固件（legacy 的 sleep.sh）也只用 -s；
        # stdout 进 $(...)、stderr 丢掉、stdin 关掉（5.19 上 lipc-wait-event 的输出曾经出现在屏幕上，见 sleep.sh）
        uw_t0=$(cut -d. -f1 /proc/uptime 2>/dev/null)
        # usbConfigured / usbUnconfigured：电脑枚举了 / 放开了 USB（充电器没有）。记在 $W/usb.host，插着电脑回 Kindle 时要用（usb_freeze_unsafe）
        uw_ev=$(lipc-wait-event -s 600 com.lab126.hal usbPlugIn,usbPlugOut,usbConfigured,usbUnconfigured </dev/null 2>/dev/null) || uw_ev=
        kill -0 "$me" 2>/dev/null || return 0
        # 插拔时间给屏保轮询用：插拔后 60 秒内 powerd 的 lipc 超时不算“卡死”（sleep.sh sleep_usb_recent）
        case "$uw_ev" in usbPlug*) cut -d. -f1 /proc/uptime > $W/usb.evt 2>/dev/null ;; esac
        case "$uw_ev" in
        usbPlugIn*) usb_ask_cancel; ( usb_ask ) </dev/null & echo $! > $W/usb.ask.pid ;;
        usbPlugOut*) rm -f $W/usb.host; usb_gone ;;
        usbConfigured*) : > $W/usb.host 2>/dev/null; t "usb: a computer configured the USB port" ;;
        usbUnconfigured*) rm -f $W/usb.host ;;
        *) # 没等到（超时）或者马上就失败了：失败时别空转
           [ "$(( $(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0) - ${uw_t0:-0} ))" -ge 5 ] 2>/dev/null || sleep 5 ;;
        esac
    done
}
usb_watch_start() {
    usb_watch_stop
    usb_watch </dev/null &
    echo $! > $W/usb.pid
}
# 停掉监视连同它的 lipc-wait-event（只杀父进程的话，订阅和管道另一头会留下来）
usb_watch_stop() {
    usb_ask_cancel
    usb_fz_stop
    rd up "$W/usb.pid"; [ -n "$up" ] || return 0
    for c in $(pgrep -P "$up" 2>/dev/null); do
        for cc in $(pgrep -P "$c" 2>/dev/null); do kill $cc 2>/dev/null; done
        kill $c 2>/dev/null
    done
    kill "$up" 2>/dev/null
    rm -f $W/usb.pid
    return 0
}
# 桌面上点了“切换”：回到 Kindle，让它进 USB 传输。和 cmd exit 一样在命令监听里直接调（do_exit / do_stop 最后 exit，监听随之结束，下次启动 / 解冻时 start_helpers 重起）。
usb_switch() {
    usb_ask_cancel
    rm -f $X/ctl/usb.ask $X/ctl/usb.gone 2>/dev/null
    date +%s > $W/usb.switched
    if usb_mtp; then
        t "usb: switching to USB transfer (MTP): returning to Kindle"
        do_exit
    else
        # USB 大容量存储（没有 MTP 的老固件）：volumd 要卸下整个用户存储，系统盘 / 容器的挂载一个都不能留。
        # 以前 stop.sh 恢复 Kindle 界面时（在卸系统盘之前）就唤醒了 volumd，它马上处理攒着的插线事件、约 1 秒后卸 /mnt/base-us，
        # 和后面的卸系统盘抢。现在 volumd 一直按住到系统盘卸完（framework.sh usb_hold_volumd，stop.sh 结尾放开）
        _us_me=$$; read -r _us_me _ < /proc/self/stat 2>/dev/null || true
        type usb_hold_volumd >/dev/null 2>&1 && usb_hold_volumd "$_us_me"
        t "usb: switching to USB transfer (mass storage): stopping Android completely (volumd held until the system image is released)"
        do_stop
    fi
}
# “不再询问”：USB_ASK=0 存进 settings.conf（设置里能改回来）
usb_noask() {
    vd_conf_set $SYS/settings.conf USB_ASK 0 || t "usb: could not save USB_ASK=0 (disk full?), settings.conf left as it was"
    settings_load 2>/dev/null; settings_publish 2>/dev/null
    t "usb: USB_ASK=0 (not asking any more)"
}

# ---- S24 / 反馈 #456（KPW4 5.10.2，Mini 0.4.93）：没有 MTP 的老固件上，冻结着回到 Kindle 以后插电脑 ----
# 返回 Kindle 默认是冻结：Android 停在内存里，系统盘（/mnt/base-us 上的镜像，loop / vdloop 挂在 $SYS）一直挂着。老固件的 USB 是大容量存储：
# 电脑枚举 USB（hal 发 usbConfigured）以后 volumd 等约 1 秒（MAX_UNMOUNT_DEFERRAL_US，最多再让延 3 次）就卸下整个 /mnt/base-us 交给电脑。
# 系统盘还挂在上面，卸不干净：系统盘和 system.sqsh 的 loop 被留在一棵摘下来的挂载树上，没有任何进程占着、谁也摘不掉，之后每次启动都报
# “系统盘被占用”（start.log：storage: system image still attached to loopd0; holders: 空），只有重启才好；冻着的 Android 的镜像同时
# 还被交给了电脑。只有在安卓里点“切换到 USB 传输”（usb_switch）才会先完全退出。
# 现在：
#  1. 冻结回 Kindle 时留一个很轻的监听（usb_fz_start）：tmpfs 里的一个小脚本，只等 hal 的 usbConfigured（lipc-wait-event，阻塞在 D-Bus 上，
#     不轮询；一小时才醒一次重新订阅），不开 /mnt/base-us 上的任何文件。等到了先 SIGSTOP volumd（它的 1 秒还没到），按住期间完全停掉
#     Android（stop.sh 的 tmpfs 副本：卸系统盘、关交换文件、摘 loop），卸完再 SIGCONT volumd，Kindle 照常进 USB 传输。充电器不会发
#     usbConfigured，冻着的 Android 不受影响。stop 超过 USBFZ_MAX_S（150 秒）还没完就先放开 volumd，不让 Kindle 的 USB 一直不通。
#     已经晚了（volumd 先卸掉了 /mnt/base-us，停止脚本跑不了）：马上杀掉冻着的 Android 不让它再写，再放开 volumd；残留下次启动时
#     自动清理（vd_swap_orphan_off 摘嵌套 loop、关交换文件）。
#  2. 插着电脑（这次运行里收到过 usbConfigured 还没拔，或 UDC 报 configured）时回 Kindle：不冻结，直接完全退出（usb_freeze_unsafe）。
#     volumd 在 Android 前台时停着，攒着的插线事件一唤醒就处理，冻结来不及挡。
#  3. 切换到 USB 传输（usb_switch）也按住 volumd 到系统盘卸完：以前 stop.sh 恢复 Kindle 界面时就唤醒了它，和后面的卸系统盘抢。
# MTP 固件（5.16.3 以后）不受影响：电脑走 MTP，不卸用户存储。

# 这台固件的 USB 传输是 MTP 吗。有 /etc/upstart/mtp.conf 并且 upstart 认得 mtp 这个任务才算（eink 模拟器在 5.13.6 上放了一个只有
# manual 的占位 mtp.conf，initctl 说 Unknown job；那里 volumd 走的还是大容量存储）。VD_TEST_MTP / VD_TEST_UMS 给测试用
usb_mtp() {
    [ -n "${VD_TEST_MTP:-}" ] && return 0
    [ -n "${VD_TEST_UMS:-}" ] && return 1
    [ -f /etc/upstart/mtp.conf ] || return 1
    initctl status mtp 2>&1 | grep -q 'Unknown job' && return 1
    return 0
}
# 现在插着电脑吗（不是充电器）：这次运行里电脑枚举过 USB 还没拔（usb_watch 记的 $W/usb.host，线还在），或者 UDC 报 configured
usb_host_attached() {
    [ -f $W/usb.host ] && usb_online && return 0
    for _uh_s in ${VD_TEST_UDC:-/sys/class/udc}/*/state; do
        [ -r "$_uh_s" ] && [ "$(cat "$_uh_s" 2>/dev/null)" = configured ] && return 0
    done
    return 1
}
# 回 Kindle 时冻结会出事吗：大容量存储固件、插着电脑
usb_freeze_unsafe() { ! usb_mtp && usb_host_attached; }

# 冻结期间的监听脚本（写到 $W/usbfz.sh 再跑：不能是 veradroid.sh 的子 shell，那样会一直开着 /mnt/base-us 上的 veradroid.sh）
usb_fz_script() {
    cat <<'USBFZ_EOF'
#!/bin/sh
# VeraDroid Mini 冻结期间的插电脑监听（usb.sh usb_fz_start 生成，S24 / #456）。参数：W VD SYS 镜像文件名 最长按住秒数
W=$1; VD=$2; SYS=$3; IMG=$4; MAXS=${5:-150}
MNT=${USBFZ_MOUNTS:-/proc/mounts}; SB=${USBFZ_SYSBLOCK:-/sys/block}     # 测试用（tests/usb_frozen_test.sh）
KA=${USBFZ_KILLALL:-killall}     # 测试用：busybox 的 sh 不看 PATH 直接跑自带的 killall，假命令只能这样换
me=$$
echo $me > $W/usbfz.pid
lg() { echo "[$(date '+%F %T') up=$(cut -d' ' -f1 /proc/uptime)] $*" >> $W/usbfz.log 2>/dev/null; }
mine() { [ -f $W/frozen ] && [ "$(cat $W/usbfz.pid 2>/dev/null)" = "$me" ]; }
held() {
    grep -q " $SYS " $MNT 2>/dev/null && return 0
    for b in $SB/loop*/loop/backing_file; do case "$(cat $b 2>/dev/null)" in */"$IMG") return 0 ;; esac; done
    return 1
}
vol_go() { rm -f $W/usb.hold; $KA -CONT volumd 2>/dev/null; }
lg "usbfz: android frozen, waiting for a computer (hal usbConfigured)"
while mine; do
    t0=$(cut -d. -f1 /proc/uptime)
    # 订两个事件：只订一个时 lipc-wait-event 只打印事件参数（这里是空行），认不出是哪个（kv-5136 模拟器实测）。usbPlugOut 收到了就接着等
    ev=$(lipc-wait-event -s 3600 com.lab126.hal usbConfigured,usbPlugOut </dev/null 2>/dev/null) || ev=
    case "$ev" in
    usbConfigured*) ;;
    usbPlugOut*) continue ;;
    *) mine || break
       [ $(( $(cut -d. -f1 /proc/uptime) - ${t0:-0} )) -ge 5 ] 2>/dev/null || sleep 5     # lipc 马上就失败了：别空转
       continue ;;
    esac
    # 第一件事：按住 volumd。它收到同一个事件后约 1 秒就卸 /mnt/base-us
    $KA -STOP volumd 2>/dev/null
    if ! mine; then $KA -CONT volumd 2>/dev/null; lg "usbfz: computer attached but android is no longer frozen: left to the normal path"; break; fi
    echo $me > $W/usb.hold
    if ! grep -q " /mnt/base-us " $MNT 2>/dev/null; then
        # 晚了一步：用户存储已经被 volumd 摘走（停止脚本也在上面）。马上杀掉冻着的 Android，让它别再写系统盘
        n=0
        for p in $(cat $W/usbfz.pids 2>/dev/null); do kill -CONT $p 2>/dev/null; kill -9 $p 2>/dev/null && n=$((n + 1)); done
        [ -f $W/freezer/vd/freezer.state ] && echo THAWED > $W/freezer/vd/freezer.state 2>/dev/null
        for p in $(cat $W/freezer/vd/tasks 2>/dev/null); do kill -9 $p 2>/dev/null && n=$((n + 1)); done
        vol_go
        lg "usbfz: too late, volumd had already unmounted /mnt/base-us: killed $n frozen android processes, volumd resumed (leftovers are cleaned on the next start)"
        exit 0
    fi
    lg "usbfz: computer attached: volumd held, stopping android and releasing the system image first"
    ( sleep $MAXS; [ "$(cat $W/usb.hold 2>/dev/null)" = "$me" ] && { rm -f $W/usb.hold; $KA -CONT volumd 2>/dev/null; lg "usbfz: stop still running after $MAXS s: volumd resumed anyway"; } ) </dev/null >/dev/null 2>&1 &
    tp=$!
    VD=$VD VD_STOP_REASON=usb-mass-storage sh $W/usbfz-stop.sh >/dev/null 2>&1
    for c in $(pgrep -P $tp 2>/dev/null); do kill $c 2>/dev/null; done; kill $tp 2>/dev/null
    if held; then lg "usbfz: stop finished but the system image is still held ($(grep -c " $SYS" $MNT) mounts)"
    else lg "usbfz: android stopped, system image released"; fi
    [ "$(cat $W/usb.hold 2>/dev/null)" = "$me" ] && vol_go
    lg "usbfz: volumd running, Kindle takes over the USB connection"
    exit 0
done
lg "usbfz: watch ended (android no longer frozen)"
USBFZ_EOF
}
# 冻结成功、Kindle 界面恢复之前调（do_exit）：大容量存储固件才起
usb_fz_start() {
    usb_fz_stop
    usb_mtp && return 0
    command -v lipc-wait-event >/dev/null 2>&1 || { t "usb: no lipc-wait-event, no plug-in watch while frozen"; return 0; }
    usb_fz_script > $W/usbfz.sh 2>/dev/null && cp -f $VD/boot/stop.sh $W/usbfz-stop.sh 2>/dev/null || { t "usb: could not write the frozen plug-in watch to $W"; return 0; }
    # 冻着的进程不会再 fork：现在记下的就是全部（晚了一步时直接杀，那时 /mnt/base-us 上的库都读不到）
    if fz_signal; then ns_pids; else cat $FZ/tasks 2>/dev/null; fi > $W/usbfz.pids
    tail -n 40 $W/usbfz.log > $W/usbfz.log.tmp 2>/dev/null && mv -f $W/usbfz.log.tmp $W/usbfz.log
    ( cd / && exec sh $W/usbfz.sh "$W" "$VD" "$SYS" "${SYSTEM_IMG##*/}" "${USBFZ_MAX_S:-150}" ) </dev/null >/dev/null 2>&1 &
    echo $! > $W/usbfz.pid
    t "usb: mass-storage firmware: watching for a computer while android is frozen (pid $!)"
}
# 停掉冻结监听（解冻 / 重新开始时，usb_watch_stop）。它正在为插线停 Android（按着 volumd）时不动它
usb_fz_stop() {
    rd _uf_p "$W/usbfz.pid"; [ -n "$_uf_p" ] || return 0
    [ "$(cat $W/usb.hold 2>/dev/null)" = "$_uf_p" ] && kill -0 "$_uf_p" 2>/dev/null && return 0
    if grep -q "usbfz.sh" /proc/$_uf_p/cmdline 2>/dev/null; then
        _uf_cs=$(pgrep -P "$_uf_p" 2>/dev/null)          # 先记下它的 lipc-wait-event，父进程先结束（不然子进程一退它又去订阅）
        kill "$_uf_p" 2>/dev/null
        for _uf_c in $_uf_cs; do kill $_uf_c 2>/dev/null; done
    fi
    rm -f $W/usbfz.pid $W/usbfz.pids
    return 0
}
