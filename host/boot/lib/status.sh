# SPDX-License-Identifier: GPL-3.0-or-later
# 状态：桌面和面板要显示的东西（电量、前光、色温、Wi-Fi、反色），写进 $X/ctl/status。只在被问时写，不定时轮询（省电）。
# 电量：桌面 / 面板显示的是 Android 的电量（HostLink.status 用 ACTION_BATTERY_CHANGED，盖掉这里的 battery=），而 Android 的电量
# 只在电池 uevent 时更新，平时靠看门狗每 3 分钟写一次 change（bat_poke_tick）。看门狗不在时（Scribe 诊断 2026-11-25：SAVER_EXIT_H
# 的自杀 bug 把看门狗杀了，Android 留着，电量停在 83 %，Kindle 已经 62 %）就一直不动。桌面 / 面板每次要状态时这里也写一次
# change：healthd 马上重读，面板 700 ms / 2.5 s 的复查就拿到新值。冻结时不写；uevent 属性太多的驱动（max77796，见 watchdog.sh）不写。
status_bat_poke() {
    { [ -f "$W/saver_frozen" ] || [ -f "$W/frozen" ]; } && return 0
    type batmirror_update >/dev/null 2>&1 && batmirror_update
    for sbp_d in ${BAT_PS_DIR:-/sys/class/power_supply}/*; do
        [ "$(cat $sbp_d/type 2>/dev/null)" = Battery ] && [ -w $sbp_d/uevent ] || continue
        [ "$(wc -l < $sbp_d/uevent 2>/dev/null | tr -d " ")" -ge 28 ] 2>/dev/null && continue
        echo change > $sbp_d/uevent 2>/dev/null
    done
    return 0
}
# 电量镜像（#409 Mini PW6 5.20.2“Mini 电量与 Kindle 电量不统一”；完整版 #246 #263 的 batmirror 移植）。
# Kindle 桌面显示的是 powerd 的 battLevel / isCharging；安卓的 healthd 读驱动原始的 capacity / status / 充电口 online，
# 两边常差一两格（mini-pw6 诊断 GN430262 0.4.79：powerd battLevel=64，同一时段 healthd l=65）。微信读书等应用里的电量、
# MiniStub 角落时钟拿不到宿主新值时用的都是安卓这个值。容器起来时把电池的 capacity / status 和各充电口的 online 换成 $W/psy
# 里的普通文件（bind mount 到只读 sysfs 的单个文件上），之后每次同步电量（看门狗 bat_poke_tick、拉面板时 status_bat_poke）
# 先按 powerd 改写这些文件，再照常发 change uevent，healthd 重读到的就是 Kindle 的值。powerd 读不到时不改。
# 文件只能原地改写（bind 的是那个 inode），不能换新文件。BAT_MIRROR=0 关掉（重启 Android 生效）。
# KS3 / KSC 不做：那里任何 powerd 的 lipc-get-prop 都可能让 powerd SIGSEGV（sleep.sh 同样跳过）。
batmirror_setup() {   # $1 = 容器根
    [ "${BAT_MIRROR:-1}" = 1 ] || return 0
    case "$(cat "$SYS/model" 2>/dev/null)" in ks3|ksc) return 0 ;; esac
    command -v lipc-get-prop >/dev/null 2>&1 || return 0
    _bm_l=$(lipc-get-prop com.lab126.powerd battLevel 2>/dev/null)
    case "$_bm_l" in ''|*[!0-9]*) return 0 ;; esac
    _bm_d=$W/psy; rm -rf "$_bm_d"; mkdir -p "$_bm_d" || return 0
    for _bm_p in "$1"/sys/class/power_supply/*; do
        _bm_n=${_bm_p##*/}; _bm_t=; [ -r "$_bm_p/type" ] && read -r _bm_t < "$_bm_p/type" 2>/dev/null
        case "$_bm_t" in
            Battery) _bm_fs="capacity status" ;;
            Mains|USB|USB_DCP|USB_CDP|USB_ACA|Wireless) _bm_fs=online ;;
            *) continue ;;
        esac
        for _bm_f in $_bm_fs; do
            [ -r "$_bm_p/$_bm_f" ] || continue
            mkdir -p "$_bm_d/$_bm_n" && cat "$_bm_p/$_bm_f" > "$_bm_d/$_bm_n/$_bm_f" 2>/dev/null || continue
            if mount --bind "$_bm_d/$_bm_n/$_bm_f" "$_bm_p/$_bm_f" 2>/dev/null; then echo "$_bm_t $_bm_n $_bm_f" >> "$_bm_d/list"
            else rm -f "$_bm_d/$_bm_n/$_bm_f"; fi
        done
    done
    [ -s "$_bm_d/list" ] || return 0
    t "battery: android reads the Kindle's own level / charging ($(tr '\n' ',' < "$_bm_d/list"))"
    batmirror_update "$_bm_l" "$(lipc-get-prop com.lab126.powerd isCharging 2>/dev/null)"
}
batmirror_update() {  # [$1 电量 $2 是否在充电]，不给就问 powerd
    [ -s "$W/psy/list" ] || return 0
    _bu_l=$1; _bu_c=$2
    [ -n "$_bu_l" ] || { _bu_l=$(lipc-get-prop com.lab126.powerd battLevel 2>/dev/null); _bu_c=$(lipc-get-prop com.lab126.powerd isCharging 2>/dev/null); }
    case "$_bu_l" in ''|*[!0-9]*) return 0 ;; esac
    [ "$_bu_l" -le 100 ] 2>/dev/null || return 0
    _bu_st=Discharging; [ "$_bu_c" = 1 ] && { _bu_st=Charging; [ "$_bu_l" -ge 100 ] && _bu_st=Full; }
    _bu_on=0
    while read -r _bu_t _bu_n _bu_f; do
        case "$_bu_f" in
            capacity) _bu_v=$_bu_l ;;
            status) _bu_v=$_bu_st ;;
            online) if [ "$_bu_c" = 1 ] && [ "$_bu_on" = 0 ]; then _bu_v=1; _bu_on=1; else _bu_v=0; fi ;;
            *) continue ;;
        esac
        _bu_x=$W/psy/$_bu_n/$_bu_f; _bu_o=; read -r _bu_o < "$_bu_x" 2>/dev/null
        [ "$_bu_o" = "$_bu_v" ] || echo "$_bu_v" > "$_bu_x" 2>/dev/null
    done < "$W/psy/list"
    return 0
}
# 状态文件里的电量跟着 powerd 走（#409）：MiniStub 的角落时钟 / 面板优先用 $X/ctl/status 的 battery=（KfbBridge.readStatus：
# 宿主值 > 0 就不看安卓的），而 status_write 只在开机、解冻、拉面板时写。一直在看书不碰面板，角落里的电量就停在几小时前
# （Kindle 那边已经掉了十几格）。看门狗每轮电量同步（bat_poke_tick，默认 3 分钟）顺手改这两行；值没变不写，文件不存在不建。
status_bat_refresh() {  # $1 电量 $2 是否在充电（powerd 的）
    case "$1" in ''|*[!0-9]*) return 0 ;; esac
    [ "$1" -le 100 ] 2>/dev/null || return 0
    [ -n "${X:-}" ] && [ -f "$X/ctl/status" ] || return 0
    _sr_c=0; [ "$2" = 1 ] && _sr_c=1
    _sr_ob=; _sr_oc=
    while IFS='=' read -r _sr_k _sr_v; do
        case "$_sr_k" in battery) _sr_ob=$_sr_v ;; charging) _sr_oc=$_sr_v ;; esac
    done < "$X/ctl/status"
    [ "$_sr_ob" = "$1" ] && [ "$_sr_oc" = "$_sr_c" ] && return 0
    _sr_p=$$; [ -r /proc/self/stat ] && read -r _sr_p _ < /proc/self/stat 2>/dev/null || true
    sed -e "s/^battery=.*/battery=$1/" -e "s/^charging=.*/charging=$_sr_c/" "$X/ctl/status" > "$X/ctl/status.tmp.$_sr_p" 2>/dev/null \
        && chmod 0644 "$X/ctl/status.tmp.$_sr_p" 2>/dev/null \
        && mv -f "$X/ctl/status.tmp.$_sr_p" "$X/ctl/status" 2>/dev/null \
        || rm -f "$X/ctl/status.tmp.$_sr_p" 2>/dev/null
    return 0
}
_st_ip_valid() {
    case "$1" in
        ''|0.*|127.*|169.254.*) return 1 ;;
        *.*.*.*) return 0 ;;
        *) return 1 ;;
    esac
}
_st_iface_ok() { # 校验无线网卡确实已连接且有默认路由，避免待机唤醒后残留旧 IP 报假在线（#367）
    _sio_d=$1
    if [ -r "${NET_SYS:-/sys/class/net}/$_sio_d/operstate" ]; then
        _sio_op=; read -r _sio_op < "${NET_SYS:-/sys/class/net}/$_sio_d/operstate" 2>/dev/null
        case "$_sio_op" in down|dormant|notpresent) return 1 ;; esac
    fi
    if [ -r "${NET_ROUTE:-/proc/net/route}" ]; then
        _sio_rt=0
        while read -r _sio_i _sio_dst _sio_gw _sio_fl _; do
            [ "$_sio_i" = "$_sio_d" ] && [ "$_sio_dst" = 00000000 ] && [ "$_sio_gw" != 00000000 ] && { _sio_rt=1; break; }
        done < "${NET_ROUTE:-/proc/net/route}" 2>/dev/null
        [ "$_sio_rt" = 1 ] || return 1
    fi
    return 0
}
_st_ip() {
    _si_out=$(ifconfig "$1" 2>/dev/null) || return 1
    case "$_si_out" in
        *"inet addr:"*) _si_t=${_si_out#*inet addr:}; _si_t=${_si_t%%[!0-9.]*} ;;
        *"inet "*) _si_t=${_si_out#*inet }; _si_t=${_si_t%%[!0-9.]*} ;;
        *) return 1 ;;
    esac
    _st_ip_valid "$_si_t" && printf '%s\n' "$_si_t"
}
status_write() {
    status_bat_poke
    p=com.lab126.powerd
    bat=$(lipc-get-prop $p battLevel 2>/dev/null)
    chg=$(lipc-get-prop $p isCharging 2>/dev/null)
    fl=$(lipc-get-prop $p flIntensity 2>/dev/null)
    flmax=$(lipc-get-prop $p flMaxIntensity 2>/dev/null)
    if [ "${FL_WARM:-lipc}" != none ]; then warm=$(lipc-get-prop $p currentAmberLevel 2>/dev/null); else warm=; fi
    wifi=$(wifi_state)
    slp=$(lipc-get-prop $p screenSaverTimeout 2>/dev/null)
    lan=
    if [ "$wifi" != 0 ]; then
        _st_iface_ok wlan0 && lan=$(_st_ip wlan0)
        [ -n "$lan" ] || { _st_iface_ok mlan0 && lan=$(_st_ip mlan0); }
    fi
    # QEMU/USB-net and some jailbreaks expose eth0 instead of wlan0.
    [ -n "$lan" ] || lan=$(_st_ip eth0)
    ssid=
    _st_wconn=0
    if [ "$wifi" = 1 ] && [ -n "$lan" ]; then
        _st_wconn=1
        ssid=$(iwgetid -r 2>/dev/null | tr -d '\r\n')
        if [ -z "$ssid" ] && command -v lipc-hash-prop >/dev/null 2>&1; then
            _st_ce=$(vd_timeout 2 lipc-hash-prop -n com.lab126.wifid currentEssid 2>/dev/null)
            # 不看 connected 字段：KPW5 的 wifid 连着时它也会写 no（cmd.sh wifi_essid_any 同样不看），面板就只剩“已连接”、没有网络名（#841）。
            # 走到这里已经核对过网卡在线、有地址和默认路由
            ssid=$(printf '%s\n' "$_st_ce" | sed -n 's/^[[:space:]]*essid = "\(.*\)"[[:space:]]*$/\1/p' | head -1 | tr -d '\r\n')
        fi
        case "$ssid" in ''|none|null) ssid= ;; esac
    fi
    inv=$(sed -n 's/^KFB_INVERT=//p' $X/settings 2>/dev/null)
    _sp=$$; read -r _sp _ < /proc/self/stat 2>/dev/null || true
    {
        echo "battery=${bat:-0}"; echo "charging=${chg:-0}"
        echo "light=${fl:-0}"; echo "lightmax=${flmax:-24}"; echo "warmth=${warm:-0}"
        echo "wifi=${wifi:-1}"; echo "wificonn=${_st_wconn:-0}"; echo "ssid=$ssid"; echo "invert=${inv:-0}"; echo "sleep=${slp:-600}"; echo "lanip=$lan"
        if [ -f /etc/upstart/veradroid-mini-boot.conf ] && [ -f "$VD/state/direct-boot.on" ]; then
            echo "directboot=1"
        else
            echo "directboot=0"
        fi
        # 机型 / 固件能力：有没有暖光看 powerd 有没有 currentAmberLevel（老机型里只有 Oasis 3 有，docs/prior-art.md 1.2）；5.16 及更老的固件没有
        # screenSaverTimeout，自动休眠时间改不了。桌面据此隐藏色温、自动休眠设置。
        # 低内存模式（lib/settings.sh）：lowmem = 现在是否生效，lowmem_setting = 用户的选择（auto / on / off），
        # kindleui = Android 在前台时 Kindle 界面的处置（keep 只暂停 / freeze 后台进程冻住 / park 框架留着、页挤进 zram /
        # stop 框架停掉：返回 Kindle 要约一分钟）
        lowmem && echo "lowmem=1" || echo "lowmem=0"
        echo "lowmem_setting=${LOWMEM:-auto}"; echo "kindleui=$(kindle_ui_mode)"
        # 系统更新（桌面的“检查系统更新”和“自动更新”设置用；容器里看不到 $VD）：装的版本、按类别编的系统、
        # 自动更新方式（1 自动安装 / notify 只提醒 / 0 关闭）、只提醒时宿主发现的新版本
        echo "sysversion=$(head -1 $VD/version 2>/dev/null | tr -cd '0-9.')"; echo "minibuild=$(head -1 $VD/build 2>/dev/null | tr -cd 'A-Za-z0-9._-')"; echo "imageclass=$(head -1 $VD/image-class 2>/dev/null | tr -cd 'A-Za-z0-9_-')"
        case "$(cat $VD/autoupdate 2>/dev/null)" in 0) echo "autoupdate=0" ;; notify) echo "autoupdate=notify" ;; *) echo "autoupdate=1" ;; esac
        echo "update_available=$(sed -n 's/^version=//p' $VD/update.available 2>/dev/null | head -1 | tr -cd '0-9.')"
        _st_memfree=$(awk '/^MemAvailable:/{a=$2} /^MemFree:/{f=$2} /^Cached:/{c=$2} END{print int((a ? a : f + c) / 1024)}' /proc/meminfo 2>/dev/null)
        _st_diskfree=$(df -kP "$SYS" 2>/dev/null | awk 'NR==2 {print int($4/1024)}')
        [ -n "$_st_diskfree" ] || _st_diskfree=$(df -k "$SYS" 2>/dev/null | awk 'NR==2 {print int($4/1024)}')
        echo "memtotal_mb=$(awk '/^MemTotal:/{print int($2/1024)}' /proc/meminfo)"; echo "memavail_mb=${_st_memfree:-0}"; echo "memfree_mb=${_st_memfree:-0}"; echo "diskfree_mb=${_st_diskfree:-0}"; echo "turbo=1"   # 3.0 内核没有 MemAvailable
        [ -n "$warm" ] && echo "haswarmth=1" || echo "haswarmth=0"
        [ -n "$slp" ] && echo "hassleeptime=1" || echo "hassleeptime=0"
        [ -n "$fl" ] && echo "haslight=1" || echo "haslight=0"
        echo "hasanim=0"
        # 自动亮度：powerd 有 flAuto，而且机器上真有光线传感器才显示这个开关。
        # 传感器的判断：iio 设备里有 in_illuminance*，或者输入设备 / sensors 类里有名字带 als / lux / light 的。
        # （PW6 普通版实测没有传感器：flAuto 属性在，但没有任何这类设备。签名版 / Scribe 没有真机验证过。）
        fla=$(lipc-get-prop $p flAuto 2>/dev/null); als=
        [ "$fla" = 1 ] && [ -n "${W:-}" ] && rm -f "$W/fl.auto_off"
        ls /sys/bus/iio/devices/*/in_illuminance* >/dev/null 2>&1 && als=1
        # powerd 自己的读数：alsLux >= 0 = 有传感器（没有传感器时是 -1，PW5 5.16.2 模拟器实测）
        [ -z "$als" ] && ls_l=$(lipc-get-prop $p alsLux 2>/dev/null) && [ "$ls_l" -ge 0 ] 2>/dev/null && als=1
        [ -z "$als" ] && cat /sys/class/input/*/device/name /sys/class/sensors/*/name /sys/bus/iio/devices/*/name 2>/dev/null | grep -qiE "(^|[^a-z])(als|lux|light)" && als=1
        if [ -n "$fla" ] && [ -n "$als" ]; then echo "haslightauto=1"; echo "lightauto=$fla"; else echo "haslightauto=0"; fi
        # 蓝牙翻页器桥（bt.sh）：bt=1 桥在跑，btdev=当前接管的设备
        type bt_status_lines >/dev/null 2>&1 && bt_status_lines
        # 电量统计（energy.sh）：batstart=Android 启动时 / 上次充电后的电量，batmins=过了几分钟，batdrain=每小时掉几 %
        type bat_status_lines >/dev/null 2>&1 && bat_status_lines
        # Wi-Fi 省电现在的状态（on / off，读不到就不写）和设置
        ps=$(type wifi_ps_state >/dev/null 2>&1 && wifi_ps_state); [ -n "$ps" ] && echo "wifips=$ps"
        echo "wifipsmode=${WIFI_PS:-auto}"
        # 机型（models/*.conf）：前光控制方式，给桌面的冷 / 暖光步进器。flcold = /sys/class/backlight 下的名字，
        # flcoldmax = 它的 max_brightness，flwarm = none | lipc，fllipc0off = 0 表示 powerd 的 0 档仍然亮（关灯另写 sysfs）
        echo "model=${MODEL_SUB:-}"
        if [ "$(cat $VD/tested 2>/dev/null)" = emulator-only ]; then
            echo "tested=emulator-only"
            if [ "${KLIB_BIND:-0}" != 1 ] && [ "${KLIB_BIND:-0}" != ro ]; then echo "klibskip=1"; else echo "klibskip=0"; fi
        fi
        if [ -n "$FL_COLD" ]; then
            echo "flcold=$FL_COLD"; echo "flcoldmax=$(cat /sys/class/backlight/$FL_COLD/max_brightness 2>/dev/null)"
            echo "flwarm=${FL_WARM:-none}"; [ "${FL_LIPC0_DIM:-0}" = 1 ] && echo "fllipc0off=0" || echo "fllipc0off=1"
        fi
    } > "$X/ctl/status.tmp.$_sp" && mv -f "$X/ctl/status.tmp.$_sp" $X/ctl/status
}
