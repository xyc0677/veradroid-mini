# SPDX-License-Identifier: GPL-3.0-or-later
# 输入：宿主侧的触摸前端 veradroid-input 独占真正的触摸屏，识别全局手势，其余原样转给一块 uinput 虚拟触摸屏，容器读这块。
# 返回 Kindle（冻结）时必须把触摸屏还给 Kindle 界面：给它发 SIGUSR1 释放，再回来时发 SIGUSR2 重新独占，虚拟设备一直在，
# 容器里绑的设备节点不会变。
# 蓝牙翻页器 / 键盘桥（可选，没有蓝牙的机型什么都不做）：触摸前端起来以后接着起，跟着放开 / 独占 / 停止
[ -f "$VD/boot/lib/bt.sh" ] && . "$VD/boot/lib/bt.sh"
type bt_start >/dev/null 2>&1 || { bt_start() { :; }; bt_release() { :; }; bt_grab() { :; }; bt_stop() { :; }; }
input_sysname() {   # $1 = 设备名；打印它的 eventN
    for d in /sys/class/input/input*; do
        [ "$(cat $d/name 2>/dev/null)" = "$1" ] && { ls $d | grep '^event'; return; }
    done
}
input_find_accel() {
    awk '/^N: Name=/ { n=tolower($0) } /^H: Handlers=/ { if (n !~ /(touch|tablet|pen|button|key|gesture_tap|veradroid|power|hall|gpio|volume)/) { dev=""; for (i=1;i<=NF;i++) if (match($i,/event[0-9]+$/)) { dev="/dev/input/" substr($i,RSTART); break } if (dev != "") { if (!pref && n ~ /(bma_interrupt|orientation)/) pref=dev; else if (!fb && n ~ /(bma2x2|kx132|accel|accelerometer|lis2d|mc34|kxtj|kxcj|stk8|lsm6|bmi160|mma8)/) fb=dev } } } END { if (pref) print pref; else if (fb) print fb }' /proc/bus/input/devices 2>/dev/null
}
# 手写笔（KS3 / Scribe 的 Wacom / EMR 笔）：找到就绑进容器（container.sh 的 event4），微信读书里也能用笔点、划（#286）。
input_find_stylus() {
    _st=$(awk '
        /^N: Name=/ { n=tolower($0) }
        /^H: Handlers=/ {
            if (n ~ /(wacom|emr|stylus|digitizer)/ && n !~ /(kindle-input-pt|veradroid|goodix-ts|focaltech|fts_ts|elan|cyttsp)/) {
                for (i=1; i<=NF; i++) if (match($i, /event[0-9]+$/)) { print "/dev/input/" substr($i, RSTART); exit }
            }
        }
    ' /proc/bus/input/devices 2>/dev/null)
    [ -n "$_st" ] && { echo "$_st"; return 0; }
    _bpl=32; case "$(uname -m 2>/dev/null)" in *64*) _bpl=64 ;; esac
    _widx=$((320 / _bpl))
    for _d in /sys/class/input/input*; do
        [ -r "$_d/capabilities/key" ] && [ -r "$_d/capabilities/abs" ] || continue
        _nm=$(cat "$_d/name" 2>/dev/null)
        case "$(echo "$_nm" | tr 'A-Z' 'a-z')" in
            *kindle-input-pt*|*veradroid*|*goodix-ts*|*focaltech*|*fts_ts*|*elan*|*cyttsp*) continue ;;
        esac
        _ev=$(ls "$_d" 2>/dev/null | grep '^event' | head -n 1)
        [ -n "$_ev" ] || continue
        [ "/dev/input/$_ev" = "$REAL" ] && continue
        awk -v widx="$_widx" '{ if (NF > widx && $(NF - widx) ~ /[13579bdfBDF]$/) exit 0; exit 1 }' "$_d/capabilities/key" 2>/dev/null || continue
        awk '{ if (NF > 0 && $NF ~ /[37bfBF]$/) exit 0; exit 1 }' "$_d/capabilities/abs" 2>/dev/null || continue
        echo "/dev/input/$_ev"
        return 0
    done
}
input_start() { input_touch_start || return 1; bt_start; return 0; }
input_touch_start() {
    # Firmware 5.19.5 renamed some PW6 touch nodes. Match common FocalTech/Elan/
    # Goodix names, then fall back to the only evdev node that is not a key device.
    REAL=$(input_find 'fts_ts|ft[0-9]|focal|touch|pt_mt|cyttsp|zforce|goodix|elan|synaptics|atmel|cypress|himax|novatek|ilitek|ili2|chipone|st16|melfas|zinitix|sec_touchscreen|touchscreen')
    if [ -z "$REAL" ]; then
        REAL=$(awk '/^N: Name=/ { n=$0 } /^H: Handlers=/ { if (n !~ /key|power|hall|gpio|button|volume/) { for (i=1;i<=NF;i++) if (match($i,/event[0-9]+$/)) { print "/dev/input/" substr($i,RSTART); exit } } }' /proc/bus/input/devices)
    fi
    [ -n "$REAL" ] || { t "input: no touch screen"; return 1; }
    t "input: real touch=$REAL"
    KFB_STYLUS=$(input_find_stylus)
    if [ -n "$KFB_STYLUS" ] && [ -c "$KFB_STYLUS" ]; then
        chmod 666 "$KFB_STYLUS" 2>/dev/null
        t "input: stylus=$KFB_STYLUS"
    else
        KFB_STYLUS=
    fi
    export KFB_STYLUS
    [ -x "$VD/bin/veradroid-input" ] || { t "input: veradroid-input missing, passing the raw touch screen through"; return 0; }
    # 多点触摸协议（按设备的 ABS 能力位：ABS_MT_SLOT = 47，ABS_MT_POSITION_X = 53）：
    #   B（有 slot）→ 走 veradroid-input（手势）；A（有 MT 坐标、没有 slot，入门款 2019 的 cyttsp5 按亚马逊 defconfig 编的是
    #   CYTTSP5_MT_A）→ veradroid-input 只认 slot，转不了，原样交给 Android（InputReader 认协议 A），没有全局手势；
    #   没有 MT 坐标 = 单点（PW5 的 goodix）→ 同样原样交给 Android。
    # PW4 / 入门款 2019 也可能装的是 goodix-ts（gt9xx，协议 B、2 点），名字带 goodix 但能走手势：按能力位判断，不按名字。
    MTP=$(touch_mt_proto "$REAL")
    t "input: multitouch protocol ${MTP}"
    case "$MTP" in A) TOUCH_RAW="protocol A" ;; none) TOUCH_RAW="single-touch" ;; *) TOUCH_RAW= ;; esac
    # 新的 veradroid-input（main 的 input/vinput.c）自己把协议 A / 单点转成 slot：有这个能力就照常走它（保留手势），只有旧程序才原样交给 Android
    [ -n "$TOUCH_RAW" ] && grep -q 'multitouch protocol A' "$VD/bin/veradroid-input" 2>/dev/null && { t "input: $TOUCH_RAW converted by veradroid-input"; TOUCH_RAW=; }
    if [ -n "$TOUCH_RAW" ] && [ "$(rot_deg)" = 0 ]; then
        KFB_TOUCH=$REAL
        chmod 666 "$KFB_TOUCH" 2>/dev/null
        t "input: $TOUCH_RAW touch screen -> raw $KFB_TOUCH (gestures disabled)"
        return 0
    fi
    case "$(cat /sys/class/input/$(basename "$REAL")/device/name 2>/dev/null)" in
        *single*)
            # PW5's goodix-ts is single-touch (ABS_X/ABS_Y + BTN_TOUCH), not MT-B.
            # Pass it through; the Android InputReader supports single-touch.
            # Rotated (KFB_ROTATE != 0): the coordinates must be turned, so it goes through veradroid-input after all.
            if [ "$(rot_deg)" != 0 ]; then
                t "input: goodix, rotated $(rot_deg): through veradroid-input"
            else
            KFB_TOUCH=$REAL
            chmod 666 "$KFB_TOUCH" 2>/dev/null
            t "input: single-touch goodix -> raw $KFB_TOUCH (gestures disabled)"
            return 0
            fi ;;
    esac
    if [ ! -e /dev/uinput ] && [ ! -e /dev/input/uinput ]; then
        modprobe uinput >/dev/null 2>&1 || true
        _ui_w=0
        while [ ! -e /dev/uinput ] && [ ! -e /dev/input/uinput ] && [ "$_ui_w" -lt 10 ]; do
            usleep 200000 2>/dev/null || sleep 1
            _ui_w=$((_ui_w + 1))
        done
    fi
    chmod 666 /dev/input/uinput /dev/uinput 2>/dev/null
    : > $W/input.log
    if [ "$KFB_GESTURES" = 0 ]; then touch $W/nogestures; else rm -f $W/nogestures; fi
    # 四角长按 2 秒。哪些角算手势由 gestures 文件里的 G_CORNERS 决定（只有配了动作的角；none 的角照样把长按给 Android），
    # 改设置后下一次触摸就生效，所以这里总是打开
    cm=2000
    gestures_write
    ACCELDEV=$(input_find_accel)
    [ -n "$ACCELDEV" ] && t "input: accel device $ACCELDEV (mode ${ACCEL_MODE:-modern})"
    if [ -n "$ACCELDEV" ] || [ "${HAS_ACCEL:-0}" = 1 ]; then ACCEL_HW=1; else ACCEL_HW=0; fi
    export ACCEL_HW
    # 边缘手势条的宽度（像素）：120 是按 300 ppi 定的（约 10 mm）；PW2 212 ppi 用 85 才是同样的 10 mm（机型文件 TOUCH_EDGE_PX）。
    # 长按 / 滑动的判定距离按同一比例（120 时就是以前的 60 / 80）
    ge=${TOUCH_EDGE_PX:-120}; case "$ge" in ''|*[!0-9]*) ge=120 ;; esac
    # FB #455：戴保护壳 / 贴膜从上边框往下划时，第一触点常落在 150-180px；放宽顶部触发带到 1.5x ge（300ppi 下 180px），仍需明显下拉才触发
    ge_top=${TOUCH_EDGE_TOP_PX:-$((ge + ge / 2))}
    case "$ge_top" in ''|*[!0-9]*) ge_top=$((ge + ge / 2)) ;; esac
    _in_win=${G_WINDOW:-0}
    case "$_in_win" in ''|*[!0-9]*) _in_win=0 ;; esac
    if [ "$_in_win" -eq 0 ] && { [ "${G_TWO_TAP:-0}" = 1 ] || [ "${G_TWO_LONG:-0}" = 1 ] || [ "${G_TWO_BACK:-0}" = 1 ] || [ "${G_TWO_SLIDE:-0}" = 1 ]; }; then
        _in_win=30
    fi
    $VD/bin/veradroid-input $REAL $W/input.log $VD/boot/action.sh --w ${viewWidth:-1272} --h ${viewHeight:-1696} --edge $ge --edge-top $ge_top --window $_in_win --edge-hold 260 --edge-swipe $((ge / 2)) --edge-back ${KFB_EDGE_BACK:-1} --corner-ms $cm --flag $W/nogestures --inject $W/inject --gconf $W/gestures --fg $X/fg --epd-fifo $X/epd.fifo $(type idle_vinput_args >/dev/null 2>&1 && idle_vinput_args || echo "--touch-stamp $X/lasttouch") ${KFB_KEYS:+--ptkeys $KFB_KEYS --ptmap ${PAGE_KEYS_MAP:-volume} --ptswap ${PAGE_KEYS_SWAP:-0}} ${ACCELDEV:+--accel $ACCELDEV --accel-mode ${ACCEL_MODE:-modern}} --rt ${INPUT_RT:-5} $(input_cpufreq_arg) $(rot_args) >$W/input.err 2>&1 &
    echo $! > $W/input.pid
    # 有实体翻页键（KO2 等）：告诉 MiniStub 起 PageKeyService（#196）。翻页键是当音量键发的，书架、文件夹浮窗不接，
    # 落到窗口默认处理里被当成调音量吃掉；那个服务把这种“没人接的音量键”收上来，把最上面的列表滚一屏。没有翻页键写 0（服务不起）
    [ -d $X/ctl ] && { if [ -n "$KFB_KEYS" ]; then echo 1; else echo 0; fi > $X/ctl/.pagekeys.tmp && chmod 644 $X/ctl/.pagekeys.tmp && mv -f $X/ctl/.pagekeys.tmp $X/ctl/pagekeys; } 2>/dev/null
    # 冷启动（veradroid.sh 设 INPUT_DEFER_WAIT=1）：触摸前端建好两个虚拟设备要一会儿，这里先返回，等它放到容器启动前
    # （input_touch_wait）：中间的时区、zram、预读这些照常做，不再干等（S2/S3，同完整版；PW5 模拟器交替 A/B：input_start 3.25 → 1.97 s）
    [ "${INPUT_DEFER_WAIT:-0}" = 1 ] && { INPUT_WAIT_PENDING=1; return 0; }
    input_touch_wait
}
input_touch_wait() {
    INPUT_WAIT_PENDING=
    # 每 50 毫秒看一次（以前 200 毫秒），最多仍是 4 秒（同完整版）
    i=0; while [ $i -lt 80 ]; do
        vt=$(input_sysname veradroid-touch); vk=$(input_sysname veradroid-keys)
        [ -n "$vt" ] && [ -n "$vk" ] && break
        usleep 50000; i=$((i + 1))
    done
    if [ -z "$vt" ]; then
        # 触摸前端没起来（崩了 / 没有 uinput）：把真正的触摸屏直接交给 Android。没有全局手势，但至少能点“返回 Kindle”，
        # 不会出现“Android 开着却点不动、Kindle 界面又停着”的死局。
        t "input: virtual touch screen did not appear, passing the raw touch screen through (no gestures)"
        input_touch_stop
        KFB_TOUCH=$REAL; KFB_KEYS_VIRT=
        chmod 666 "$KFB_TOUCH" 2>/dev/null
        export KFB_TOUCH KFB_KEYS_VIRT
        return 0
    fi
    KFB_TOUCH=/dev/input/$vt; KFB_KEYS_VIRT=/dev/input/$vk
    # 3.0 内核的老 Kindle 没有 devtmpfs / udev：uinput 新建的设备没有 /dev/input/eventN 节点（PW3 模拟器实测），
    # 按 sysfs 里的设备号自己建
    for n in $vt $vk; do
        [ -e /dev/input/$n ] && continue
        dev=$(cat /sys/class/input/$n/dev 2>/dev/null)
        [ -n "$dev" ] && mknod /dev/input/$n c ${dev%%:*} ${dev##*:} && t "input: mknod /dev/input/$n ($dev)"
    done
    chmod 666 $KFB_TOUCH $KFB_KEYS_VIRT
    export KFB_TOUCH KFB_KEYS_VIRT
    t "input: touch $REAL -> $KFB_TOUCH, keys $KFB_KEYS_VIRT"
}
# 触摸屏的多点协议：B | A | none（读不到能力位时当 B，和以前一样走 veradroid-input）
touch_mt_proto() {
    caps=$(cat /sys/class/input/$(basename "$1")/device/capabilities/abs 2>/dev/null)
    [ -n "$caps" ] || { echo B; return; }
    set -- $caps; n=$#
    # 32 位内核：每个字 32 位，最后一个字是 0..31。第 47、53 位都在倒数第二个字里（第 15、21 位）
    [ $n -ge 2 ] || { echo none; return; }
    eval "w=\${$((n - 1))}"
    sl=$(( 0x$w & 0x8000 )); px=$(( 0x$w & 0x200000 ))
    if [ $sl != 0 ]; then echo B; elif [ $px != 0 ]; then echo A; else echo none; fi
}
# 开机完成后看一眼 Android 有没有真的打开触摸屏；没有就换个名字重新交一次（EventHub 盯着目录里的新文件）。以前没打开就一直点不动，只能重启
input_open_check() {
    [ -f $W/pid ] && [ -f $W/input.pid ] && [ ! -f $W/frozen ] && [ ! -f $W/saver_frozen ] || return 0
    _io_ss=$(pidof system_server 2>/dev/null); _io_ss=${_io_ss%% *}; [ -n "$_io_ss" ] || return 0
    _io_ci=/proc/$(cat $W/pid)/root/dev/input; [ -d "$_io_ci" ] || return 0
    _io_fd=$(ls -l /proc/$_io_ss/fd 2>/dev/null); [ -n "$_io_fd" ] || return 0
    _io_vt=$(input_sysname veradroid-touch); _io_dn=$(cat /sys/class/input/$_io_vt/dev 2>/dev/null); [ -n "$_io_vt" ] && [ -n "$_io_dn" ] || return 0
    for _io_e in event0 $(cat $W/input.nodes 2>/dev/null); do
        printf '%s\n' "$_io_fd" | grep -q "/dev/input/$_io_e\$" && { t "input: android has the touch screen open ($_io_e)"; return 0; }
    done
    _io_m=$(ls -l "$_io_ci/event0" 2>/dev/null | cut -c1-10)
    _io_j=20; while [ -e "$_io_ci/event$_io_j" ] && [ $_io_j -lt 39 ]; do _io_j=$((_io_j + 1)); done
    mknod -m 666 "$_io_ci/event$_io_j" c ${_io_dn%%:*} ${_io_dn#*:} 2>/dev/null && echo event$_io_j >> $W/input.nodes
    t "input: android had not opened the touch screen (event0 ${_io_m:-missing}), handed it over again as event$_io_j"
}
input_release() { bt_release; alive $W/input.pid && kill -USR1 "$(cat $W/input.pid)" 2>/dev/null; }
input_grab()    { bt_grab; alive $W/input.pid && kill -USR2 "$(cat $W/input.pid)" 2>/dev/null; }
input_stop()    { bt_stop; input_touch_stop; }
input_touch_stop() { alive $W/input.pid && kill "$(cat $W/input.pid)" 2>/dev/null; rm -f $W/input.pid; }

# Direct-Boot post-boot health check (10s after app launch): re-assert EVIOCGRAB on real touch or restart
# veradroid-input if late udev/framework race broke top-edge pull-down gestures.
input_direct_boot_verify() {
    [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ] || [ ! -f "$W/pid" ] && return 0
    [ "${KFB_GESTURES:-1}" = 0 ] || rm -f "$W/nogestures" 2>/dev/null
    _db_vt=$(input_sysname veradroid-touch)
    if alive "$W/input.pid" && [ -n "$_db_vt" ]; then
        input_grab
        t "[direct-boot] input health check: re-asserted grab on veradroid-input (pid $(cat $W/input.pid 2>/dev/null), $_db_vt)"
        return 0
    fi
    t "[direct-boot] input health check: veradroid-input missing or dead, restarting"
    input_touch_stop
    if input_touch_start; then
        _db_ci=/proc/$(cat "$W/pid" 2>/dev/null)/root/dev/input
        if [ -d "$_db_ci" ]; then
            for _db_e in $(cat "$W/input.nodes" 2>/dev/null); do
                case "$_db_e" in event2[0-9]|event3[0-9]) rm -f "$_db_ci/$_db_e" 2>/dev/null ;; esac
            done
            : > "$W/input.nodes"
            _db_j=20
            for _db_d in $KFB_TOUCH $KFB_KEYS_VIRT; do
                _db_dn=$(cat "/sys/class/input/${_db_d##*/}/dev" 2>/dev/null)
                while [ -e "$_db_ci/event$_db_j" ] && [ "$_db_j" -lt 39 ]; do _db_j=$((_db_j + 1)); done
                [ -n "$_db_dn" ] && mknod -m 666 "$_db_ci/event$_db_j" c "${_db_dn%%:*}" "${_db_dn#*:}" 2>/dev/null && echo "event$_db_j" >> "$W/input.nodes"
                _db_j=$((_db_j + 1))
            done
            t "[direct-boot] input health check: restarted veradroid-input -> $(tr '\n' ' ' < "$W/input.nodes")"
        fi
    fi
}

# 触摸加速（veradroid-input --cpufreq，BOOST_MS / BOOST_KHZ 在 $W/gestures 里）：有 cpufreq 的内核才给
input_cpufreq_arg() {
    for d in /sys/devices/system/cpu/cpu0/cpufreq /sys/devices/system/cpu/cpufreq/policy0; do
        [ -w $d/scaling_min_freq ] && { echo "--cpufreq $d"; return 0; }
    done
}
