# SPDX-License-Identifier: GPL-3.0-or-later
# 暂停 / 恢复 Kindle 界面（“普通模式”：只暂停，不停 lab126_gui 和 KPPMainApp）。
# 原理和实测见 docs/survey-analysis-pw6.md 第 9.4 节。
#   暂停：存下当前帧缓冲 → 关 pillow → SIGSTOP awesome 和 volumd → 禁用翻页键设备 → 停一小批服务（记下来）→ core_pattern 改 |/bin/true
#   恢复：写回帧缓冲 → 整屏刷新 → 启用输入设备 → SIGCONT → 开 pillow → 叫应用管理器回书库主页 → 起回服务 → 还原 core_pattern
# 不停：lab126_gui（电源键和休眠要靠它）、KPPMainApp（冷启动要 30 秒）、powerd、wifid、otav3 / otaupd。
# 读小文件不起进程（看门狗一轮里七成的外部命令是 $(cat 小文件)，走查 12-25）。每个用到的文件自己带一份定义：有的库会被单独引用。
# fis <文件> <值>：文件第一行等于这个值（代替 [ "$(cat f 2>/dev/null)" = v ]）；rd <变量> <文件>：第一行读进变量，读不了时变量为空并返回 1。
fis() { _fi=; [ -r "$1" ] && { read -r _fi < "$1"; } 2>/dev/null; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] || return 1; { read -r "$1" < "$2"; } 2>/dev/null; return 0; }
FWD=$W/fw
# Android 在前台时怎么处置 Kindle 自己的界面和后台程序：设置 KINDLE_UI（lib/settings.sh 的 kindle_ui_mode 把它解析成下面三种之一）。
#   keep    只做上面这些（pillow 关、awesome / volumd SIGSTOP、停 FW_BASE 那一小批服务）。
#   freeze  另外把 FW_FREEZE_PROCS 里的进程 SIGSTOP，回 Kindle 前 SIGCONT。不腾内存，只是保证它们不再醒来；返回和 keep 一样快。
#           只能冻“没有人会通过 lipc 去问它”的进程：KT5 模拟器实测，把 Java 框架（cvm）SIGSTOP 之后电源键 46 秒内都没反应
#           （powerd 要读 com.lab126.kaf 的 frameworkStarted，对方冻着就一直等），所以 cvm 永远不在冻结名单里。
#   stop    把 Java 框架（upstart 任务 framework，进程 cvm）和书库程序（kppmainapp）停掉，内存真正让出来
#           （KT5 模拟器实测：可用内存 +50 MB、交换区空出约 70 MB；PW6 真机上 java + KPPMainApp 约 70 MB 常驻 + 110 MB 在 zram 里）。
#           代价是返回 Kindle 时框架要冷启动（约一分钟，屏幕上有提示），而且返回 = 完全退出 Android（settings_load 强制 RETURN_MODE=off；
#           Mini 单应用 > 350 MB 例外：冻结留在内存，冻着的页让进 zram，见 settings.sh mini_freeze_return_ok）。
#           框架一停，依赖它的任务（fastmetrics、kmc、whisperstore、poll_daemons、progressivedownloads、juno-acs-helper……）跟着停，
#           start framework 不会把它们带回来：停之前记下当时在跑的全部任务（$FWD/running0），回来时把没回来的逐个起回去。
#           框架停着时 powerd 读不到 frameworkStarted，会当成“还在开机”而不理电源键（模拟器实测如此）：
#           bin/vdkaf（tools/vdkaf/vdkaf.c）在这期间顶替 com.lab126.kaf 发布 frameworkStarted=1。没有 vdkaf 就退回 keep。
#   park    （perf/kui-freeze，低内存机型 auto 的默认，256 MB 机型除外）框架和书库程序都不停：书库程序照 freeze SIGSTOP，
#           框架（cvm，不能 SIGSTOP，见上）照常跑着、和书库程序 / pillowd 一起放进 memory cgroup vdkui（swappiness 100、
#           软上限 0），Android 起来、zram 开了以后把这个组一次性挤到 KUI_PARK_KEEP_KB（默认 16 MB）常驻、其余换进 zram（kui_park）。
#           电源键照常（cvm 在跑，只是要从 zram 换回几页）。回 Kindle：出组（组不删，下次复用）+ SIGCONT + 回主页，不用冷启动（kui_unpark）。
#           返回方式不强制完全退出（和 keep / freeze 一样按 RETURN_MODE）。
# 低内存模式（lowmem）下书库程序 KPPMainApp 在 keep / freeze 时也停（一直如此：它常驻约 40 MB，冷启动十几到三十秒）。
# 不管哪种方式都不碰：powerd、lipc / dbus、appmgrd、wifid / wifim / cmd（Wi-Fi）、lab126_gui、X。
# 恢复只有一个入口 framework_start（stop.sh、冻结返回、容器意外退出后看门狗调的 stop.sh 都走它）：
# 它按 $FWD 里记下的东西恢复，不依赖当时的设置，所以中途改设置或脚本被杀都不会留下冻着 / 停着的 Kindle 界面。
FW_BASE="mtp stored webreader kfxreader kfxview todo tmd rcm archive scanner stackdumpd"
# freeze 名单只放实测过“冻着也没人等它”的进程（KT5 模拟器，按一下电源键到 powerd 进屏保的时间）：
#   什么都不冻 0.7 秒；冻 KPPMainApp 0.6 秒（可以冻）；冻 fastmetrics 64 秒、期间 powerd 自己的 lipc 属性全部超时（不能冻：
#   powerd 同步给它报指标）；冻 cvm 46 秒以上没反应（不能冻）。
# PW6 上还有 weblabdaemon、minerva_service、KindleDocumentIndexerService、KindleSyncService，模拟器镜像里没有这些进程，
# 没法做同样的测试，不放进来：冻着的 lipc 对端会让调用方（包括 powerd）挂住。
FW_FREEZE_PROCS="KPPMainApp"

fw_services() {
    FW_SERVICES="$FW_BASE"
    FW_MODE=$(kindle_ui_mode)
    if [ "$FW_MODE" = stop ]; then
        if [ ! -f /etc/upstart/framework.conf ]; then FW_MODE=keep
        elif [ ! -x "$(vdkaf_bin)" ]; then
            t "fw: KINDLE_UI=stop wanted but bin/vdkaf is missing (the power key would stop working): keeping the framework"; FW_MODE=keep
        elif [ "$(cat $SYS/vdkaf.bad 2>/dev/null)" = "$(vdkaf_id)" ]; then
            # 这个固件 + 这个 vdkaf 上次没能顶替成功（见 framework_stop 里的自检）：不再停框架，免得每次进来都白白重启它一遍
            t "fw: vdkaf did not work on this firmware last time ($SYS/vdkaf.bad): keeping the framework"; FW_MODE=keep
        fi
    fi
    # park：书库程序不停（冷启动十几到三十秒），冻住后挤进 zram
    # 用户自己选了“回 Kindle 更快”（KINDLE_UI=freeze / keep，面板里的选项）：书库程序也不停——停了回来还是要冷启动十几到三十秒，
    # 等于白选（调研线 12-22）。freeze 会把它 SIGSTOP 住（实测电源键不受影响），冻着的页由内核换进压缩内存。
    _fw_fast=0; case "${KINDLE_UI:-auto}" in keep|freeze) [ "$FW_MODE" = keep ] || [ "$FW_MODE" = freeze ] && _fw_fast=1 ;; esac
    if [ "$FW_MODE" != park ] && [ "$_fw_fast" = 0 ] && { lowmem || [ "$FW_MODE" = stop ]; } && [ -f /etc/upstart/kppmainapp.conf ]; then FW_SERVICES="$FW_SERVICES kppmainapp"; fi
    [ "$FW_MODE" = stop ] && FW_SERVICES="$FW_SERVICES framework"
    # Kindle 顶部的状态栏（5.19+ 的 JunoStatusBarDriver）：它会往屏幕上画时钟，Android 在前台时不能让它跑。书库程序留着的方式下冻住它；
    # 书库程序也停的方式下照旧停掉（省内存）。为什么不能一律停掉：见 fw_bar_thaw
    FW_BAR=
    if [ -f "${FW_BAR_CONF:-/etc/upstart/statusbar.conf}" ]; then
        case " $FW_SERVICES " in *" kppmainapp "*|*" framework "*) FW_SERVICES="$FW_SERVICES statusbar" ;; *) FW_BAR=freeze ;; esac
    fi
    return 0
}
# 状态栏冻住 / 放开（#496 #657：Scribe 返回 Kindle 时整个界面先偏在上方，一秒后才正常）。以前返回时状态栏服务放在后台晚几秒才起，
# 它的窗口不在，awesome 就把书库撑成整屏（主页从 y=101 变成 y=0），状态栏出来又推回去——不是帧缓冲偏移。
# KS3 5.20.2 模拟器：停服务的做法返回后偏上约 2 秒；冻住的做法窗口位置全程不变，电源键进屏保 / 唤醒的时间也不变（0.2 秒）。
fw_bar_freeze() {
    [ "$FW_BAR" = freeze ] || return 0
    _bz=$(pidof JunoStatusBarDriver 2>/dev/null); [ -n "$_bz" ] || return 0
    echo "$_bz" > $FWD/frozenbar
    kill -STOP $_bz 2>/dev/null
    return 0
}
# 要在放开 awesome 之前调
fw_bar_thaw() {
    if [ -f $FWD/frozenbar ]; then
        killall -CONT JunoStatusBarDriver 2>/dev/null
        rm -f $FWD/frozenbar
        pidof JunoStatusBarDriver >/dev/null 2>&1 && return 0
    elif ! grep -qx statusbar $FWD/stopped 2>/dev/null || grep -qx framework $FWD/stopped 2>/dev/null; then return 0; fi
    # 停掉过的（低内存方式）/ 冻着的时候没了的：现在就起，别等后台那一批
    rm -f /var/run/upstart/statusbar.restarts /var/local/upstart/statusbar.restarts 2>/dev/null
    ( cd / && _fw_tmo 15 start statusbar ) </dev/null >/dev/null 2>&1 &
    return 0
}
# #529：单次外部命令超时保护（兼容单独 source framework.sh 的测试环境，无 vd_timeout 时退回直接执行）
_fw_tmo() {
    _ft_s=$1; shift
    if type vd_timeout >/dev/null 2>&1; then vd_timeout "$_ft_s" "$@"; return $?; fi
    # 回 Kindle 之后的后台任务（framework_start 结尾的 setsid sh -c）只加载了本文件，没有 common.sh 里的 vd_timeout：以前这里直接执行，
    # 那里所有“加了超时”的命令其实都没有超时（走查 12-23：书库被调试器附上时 lipc-probe 会挂约一分钟）。用 timeout 命令兜底，
    # BusyBox 新老两种写法都试一下；连 timeout 都没有才直接执行。
    if [ -z "${_FW_TMO_STYLE:-}" ]; then
        if timeout 5 true 2>/dev/null; then _FW_TMO_STYLE=new
        elif timeout -t 5 true 2>/dev/null; then _FW_TMO_STYLE=old
        else _FW_TMO_STYLE=none; fi
    fi
    case $_FW_TMO_STYLE in
        new) timeout "$_ft_s" "$@" ;;
        old) timeout -t "$_ft_s" "$@" ;;
        *) "$@" ;;
    esac
}
# 单调秒数（用于真实耗时预算控制，防止单次 lipc/initctl 挂起把固定次数循环拉长到数分钟）
_fw_now_s() {
    _fn_u=
    [ -r /proc/uptime ] && read -r _fn_u _ < /proc/uptime 2>/dev/null || true
    _fn_u=${_fn_u%%.*}
    case "$_fn_u" in ''|*[!0-9]*) date +%s 2>/dev/null || echo 0 ;; *) echo "$_fn_u" ;; esac
}
# 当前在跑的 upstart 任务名（一行一个）
fw_running() { _fw_tmo 5 initctl list 2>/dev/null | awk '$2 ~ /^start\// {print $1}'; }

# “这个固件 + 这个 vdkaf”的标识：自检失败时记进 $SYS/vdkaf.bad，固件升级或 vdkaf 换了就自动再试一次
vdkaf_id() { echo "$(cat /etc/prettyversion.txt 2>/dev/null | head -1) $(wc -c < "$(vdkaf_bin)" 2>/dev/null)"; }
# legacy：vdkaf 要和 Kindle 自己的 liblipc 动态链接。5.16 起的固件是硬浮点（/lib/ld-linux-armhf.so.3），
# 更老的（PW2 5.12、Voyage 5.13 等）是软浮点（只有 /lib/ld-linux.so.3）：用 bin/vdkaf-sf（tools/cross/build-vdkaf.sh）。
vdkaf_bin() { if [ -e /lib/ld-linux-armhf.so.3 ]; then echo "$VD/bin/vdkaf"; else echo "$VD/bin/vdkaf-sf"; fi; }
# 框架停着的时候顶替 com.lab126.kaf（见上）。等框架真的退出、名字空出来再起；框架回来之前先停掉。
vdkaf_start() {
    vb=$(vdkaf_bin); [ -x "$vb" ] || return 0
    rd _vp "$W/vdkaf.pid"
    if [ -n "$_vp" ] && kill -0 "$_vp" 2>/dev/null; then
        t "fw: vdkaf already running (pid $_vp)"
        return 0
    fi
    # 3–9 号文件描述符一律关掉再起：vdkaf 会一直活到回 Kindle，从启动脚本继承来的描述符（日志、命令管道，可能还有系统盘上的文件）
    # 跟着它一起留着——系统盘卸不干净，安装器更新时还会把它当成“占着旧系统盘的进程”结束掉（#568 真机上每次更新后它都没了）
    ( cd / && exec "$vb" 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- ) </dev/null >>$W/vdkaf.log 2>&1 &
    echo $! > $W/vdkaf.pid
    t "fw: vdkaf started (pid $!)"
}
vdkaf_stop() {
    rd p "$W/vdkaf.pid"; rm -f $W/vdkaf.pid
    if [ -n "$p" ] && kill "$p" 2>/dev/null; then
        _vki=0
        while [ $_vki -lt 10 ] && kill -0 "$p" 2>/dev/null; do usleep 100000 2>/dev/null || sleep 1; _vki=$((_vki + 1)); done
        kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>/dev/null
        t "fw: vdkaf stopped"
    fi
    return 0
}
# freeze：记下冻了哪些 pid，恢复时按记录 SIGCONT（进程名可能已经换了 pid，所以 CONT 时名字和 pid 都发一遍）
fw_freeze() {
    : > $FWD/frozen
    for n in $FW_FREEZE_PROCS; do
        for p in $(pidof $n 2>/dev/null); do kill -STOP $p 2>/dev/null && echo "$n $p" >> $FWD/frozen; done
    done
    [ -s $FWD/frozen ] && t "fw: frozen: $(cut -d' ' -f1 $FWD/frozen | sort -u | tr '\n' ' ')"
    return 0
}
# “更快”方式（freeze）回来：书库程序刚解冻，主线程要把自己的内存从压缩内存里换回来。它每 3–4 秒自检一次主线程，连着三次没应
# 就把自己杀掉（FREEZE DETECTED ON NATIVE THREAD），之后主页空白三四分钟（走查 12-23：返回 15 次坏 2 次；出事那次十来个 Kindle 服务
# 正好一起启动，CPU 占满）。给它让路：解冻后 FW_LIB_BOOST_S（默认 25）秒内把它的优先级提高，其余服务晚 FW_BG_DELAY（默认 8）秒
# 再起（framework_start）。出了事还有 fw_home_check 兜底。没有 renice 的固件只做“晚起服务”那一半。
fw_lib_boost() {
    command -v renice >/dev/null 2>&1 || return 0
    _lb_p=$(pidof KPPMainApp 2>/dev/null); [ -n "$_lb_p" ] || return 0
    # 不带 -n：BusyBox 的 renice -n 是“在现在的基础上加”，带着它还原时 +0 等于没还原，每次返回再减 10，一直压到 -20
    #（走查 12-23 实测）。不带 -n 是设成指定值，util-linux 的 renice 也认这个老写法。
    renice -10 -p $_lb_p >/dev/null 2>&1 || return 0
    ( sleep ${FW_LIB_BOOST_S:-25}; renice 0 -p $_lb_p >/dev/null 2>&1 ) </dev/null >/dev/null 2>&1 &
    t "fw: library app (pid $(echo $_lb_p)) gets priority for ${FW_LIB_BOOST_S:-25}s after the thaw"
    return 0
}
fw_unfreeze() {
    [ -f $FWD/frozen ] || return 0
    while read n p; do kill -CONT $p 2>/dev/null; done < $FWD/frozen
    for n in $(cut -d' ' -f1 $FWD/frozen | sort -u); do killall -CONT $n 2>/dev/null; done
    rm -f $FWD/frozen
    return 0
}

# ---- park（KINDLE_UI=park）：Kindle 界面留在内存里、页挤进 zram ----
# 放进组的进程：框架、书库程序、pillow（都是 lab126_gui 下面常驻的大块；X / awesome 小，不动）
KUI_CG=${KUI_CG:-${KUI_CG_ROOT:-/sys/fs/cgroup/memory}/vdkui}
KUI_PARK_PROCS=${KUI_PARK_PROCS:-"cvm KPPMainApp pillowd"}
kui_kb() { awk -v b="$(cat "$1" 2>/dev/null)" 'BEGIN { printf "%d", b / 1024 }'; }
# 进组（前台暂停时，后台那一段里做）。组建好就把 oom_kill_disable 打开：挤压那一瞬间组里有上限，
# 万一框架正好要分配内存又换不出去，是等一下而不是被组内 OOM 杀掉（之后上限马上撤掉）。
kui_park_enter() {
    _kc=$KUI_CG
    [ -d "$_kc" ] || mkdir "$_kc" 2>/dev/null || { t "fw: park: cannot create $_kc"; return 1; }
    echo 3 > "$_kc/memory.move_charge_at_immigrate" 2>/dev/null || echo 1 > "$_kc/memory.move_charge_at_immigrate" 2>/dev/null
    echo 100 > "$_kc/memory.swappiness" 2>/dev/null
    echo 1 > "$_kc/memory.oom_control" 2>/dev/null
    echo 0 > "$_kc/memory.soft_limit_in_bytes" 2>/dev/null
    : > $FWD/parked
    for _kn in $KUI_PARK_PROCS; do
        for _kp in $(pidof $_kn 2>/dev/null); do
            echo $_kp > "$_kc/cgroup.procs" 2>/dev/null && echo "$_kn $_kp" >> $FWD/parked
        done
    done
    t "fw: park: $(cut -d' ' -f1 $FWD/parked | sort -u | tr '\n' ' ')in $_kc ($(kui_kb $_kc/memory.usage_in_bytes) KB charged)"
    return 0
}
# 挤压：等 zram 开起来（最多 KUI_PARK_WAIT 秒，Android 开机时 zram_on 在暂停之后），把组的上限压到 KUI_PARK_KEEP_KB，
# 内核当场把超出的页换出去；压不下去（EBUSY）就放宽一倍再试，最后把上限撤掉，只留一个小的软上限（以后内存紧时先回收这个组超出的部分）。
kui_park_squeeze() {
    _kc=$KUI_CG
    [ -s $FWD/parked ] && [ -d "$_kc" ] || return 0
    _kw=0
    while [ $_kw -lt ${KUI_PARK_WAIT:-120} ] && [ ! -f $FWD/abort ]; do
        [ "$(awk '/^SwapTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null)" -gt 0 ] 2>/dev/null && break
        sleep 1; _kw=$((_kw + 1))
    done
    [ -f $FWD/abort ] && return 0
    _ku0=$(kui_kb "$_kc/memory.usage_in_bytes")
    _kt=$((${KUI_PARK_KEEP_KB:-16384} * 1024)); _kok=; _ki=0
    while [ $_ki -lt 4 ]; do
        echo $_kt > "$_kc/memory.limit_in_bytes" 2>/dev/null && { _kok=1; break; }
        _kt=$((_kt * 2)); _ki=$((_ki + 1))
    done
    echo -1 > "$_kc/memory.limit_in_bytes" 2>/dev/null
    # 软上限留出框架自己日常要用的那一点（KUI_PARK_SOFT_KB，默认 24 MB），不能一直是 0：框架（cvm）没停、定时醒来做事，软上限 0
    # 时全局一缺内存内核就先把它回收到几乎一页不剩（#772 OA2 4.1 内核：常驻 688 KB、129 MB 在交换区，锁屏一小时换入 41 万页，
    # cvm 累计 147 分钟 CPU），它一动又全部换回来，周而复始：卡、白屏、费电。超出这个数的页照旧先回收它。
    echo $((${KUI_PARK_SOFT_KB:-24576} * 1024)) > "$_kc/memory.soft_limit_in_bytes" 2>/dev/null
    [ -n "$_kok" ] && _kok=ok || _kok="busy, left to the kernel"
    t "fw: park: squeezed $_ku0 KB -> $(kui_kb "$_kc/memory.usage_in_bytes") KB resident (limit $((_kt / 1024)) KB $_kok, waited ${_kw}s for swap)"
    return 0
}
# 出组：进程挪回根组，组留着下次再用（不删）。不看 $FWD（被清掉 / 记录不全也要把进程挪出来）；换出去的页由进程用到时自己换回来。
# 为什么不删组（fix/park-soak）：4.9 内核 v1 memory cgroup 一律记内核内存，框架在组里时分配的 vm_area_struct / anon_vma /
# anon_vma_chain 等记在这个组自己的 slab 副本上（/sys/kernel/slab/anon_vma_chain/cgroup/anon_vma_chain(<id>:vdkui)）。
# 进程挪回根组不会带走这些对象，cvm 一直活着就一直不释放，rmdir 之后组成了删不掉的“僵尸”：PW5 模拟器 12 轮进出，
# /proc/cgroups 的 memory 组数从 5 涨到 17（每轮 +1），每个死组挂着最多二十多个 slab 副本。复用同一个组就只有一份。
kui_unpark() {
    _kc=$KUI_CG
    [ -d "$_kc" ] || { rm -f $FWD/parked 2>/dev/null; return 0; }
    echo -1 > "$_kc/memory.limit_in_bytes" 2>/dev/null
    for _kp in $(cat "$_kc/cgroup.procs" 2>/dev/null); do echo $_kp > "${_kc%/*}/cgroup.procs" 2>/dev/null; done
    # 根组 move_charge_at_immigrate 是 0，挪回去的进程有一部分页（模拟器实测约 20 MB）还记在这个组上。组不删了，
    # 就把“先回收我”的设置撤掉（swappiness 跟根组、软上限不限），Kindle 在前台时这些页和别的页一样对待；下次进组再设回去
    cat "${_kc%/*}/memory.swappiness" > "$_kc/memory.swappiness" 2>/dev/null
    echo -1 > "$_kc/memory.soft_limit_in_bytes" 2>/dev/null
    rm -f $FWD/parked 2>/dev/null
    return 0
}

fb_geom() {
    _fg_fb=${FB:-/sys/class/graphics/fb0}
    FB_STRIDE=; [ -r "$_fg_fb/stride" ] && read -r FB_STRIDE < "$_fg_fb/stride" 2>/dev/null || true
    FB_STRIDE=$(printf '%s' "$FB_STRIDE" | tr -dc '0-9')
    FB_PANY=$(cut -d, -f2 "$_fg_fb/pan" 2>/dev/null | tr -dc '0-9')
    case "$FB_PANY" in ''|*[!0-9]*) FB_PANY=0 ;; esac
    FB_ROWS=$(sed -n 's/.*x\([0-9]*\)p.*/\1/p' "$_fg_fb/modes" 2>/dev/null | head -1)
    FB_ROT=; [ -r "$_fg_fb/rotate" ] && read -r FB_ROT < "$_fg_fb/rotate" 2>/dev/null || true
    FB_ROT=$(printf '%s' "$FB_ROT" | tr -dc '0-9')
}

# #496（Kindle Scribe 返回 Kindle 时短暂偏移在上方 1 秒）：
# 1. 冻结返回（do_exit）此前未恢复 $W/fb0.rotate.orig；写 fb0/rotate 或显示桥运行也会改变当前 fb0/pan（yoffset）与 stride/rows。
# 2. 先恢复进入 Android 前的 fb0/rotate，再实时读取当前 fb_geom：
#    - 仅当 stride / rows / rotate 与保存的 $FWD/geom 一致时，才按当前实时 FB_PANY（yoffset）写回 kindle-screen.raw 并刷新；
#    - 若几何或旋转不一致，跳过错位的 raw 写回与刷屏，避免把偏移/错行画面闪到屏幕上 1 秒，交给随后的 kindle_home 干净重绘。
fw_fb_restore() {
    _fr_fb=${FB:-/sys/class/graphics/fb0}
    _fr_dev=${FB_DEV:-/dev/fb0}
    if [ -r "$W/fb0.rotate.orig" ] && [ -w "$_fr_fb/rotate" ]; then
        _fr_orig=; read -r _fr_orig < "$W/fb0.rotate.orig" 2>/dev/null || true
        _fr_orig=$(printf '%s' "$_fr_orig" | tr -dc '0-9')
        _fr_cur=; [ -r "$_fr_fb/rotate" ] && read -r _fr_cur < "$_fr_fb/rotate" 2>/dev/null || true
        _fr_cur=$(printf '%s' "$_fr_cur" | tr -dc '0-9')
        if [ -n "$_fr_orig" ] && [ "$_fr_orig" != "$_fr_cur" ]; then
            printf '%s\n' "$_fr_orig" > "$_fr_fb/rotate" 2>/dev/null && t "fw: restored fb0/rotate ${_fr_cur:-?} -> $_fr_orig before screen restore"
        fi
    fi
    set -- $(cat "$FWD/geom" 2>/dev/null)
    _fr_ss=${1:-}; _fr_sp=${2:-0}; _fr_sr=${3:-}; _fr_srot=${4:-}
    if [ -f "$SYS/kindle-screen.stale" ]; then      # 存的是我们自己的提示页：清成白屏，等 awesome 醒了让 X 整屏重画
        [ -x "$FBINK" ] && "$FBINK" -q -c 2>/dev/null
        return 0
    fi
    [ -f "$SYS/kindle-screen.raw" ] && [ -n "$_fr_ss" ] && [ -n "$_fr_sr" ] || return 0
    fb_geom
    _fr_ok=1
    if [ -n "$FB_STRIDE" ] && [ "$FB_STRIDE" != "$_fr_ss" ]; then _fr_ok=0; fi
    if [ -n "$FB_ROWS" ] && [ "$FB_ROWS" != "$_fr_sr" ]; then _fr_ok=0; fi
    if [ -n "$_fr_srot" ] && [ -n "$FB_ROT" ] && [ "$FB_ROT" != "$_fr_srot" ]; then _fr_ok=0; fi
    if [ "$_fr_ok" = 1 ]; then
        _fr_seek=${FB_PANY:-0}
        if [ "$_fr_seek" != "$_fr_sp" ]; then
            t "fw: fb0 yoffset changed (${_fr_sp} -> ${_fr_seek}), restoring kindle screen at live yoffset=${_fr_seek}"
        fi
        dd if="$SYS/kindle-screen.raw" of="$_fr_dev" bs="$_fr_ss" seek="$_fr_seek" count="$_fr_sr" 2>/dev/null
        # 写回后整屏刷一次：书库没变时它不重画，墨水屏会一直停在我们的画面上
        [ -x "$FBINK" ] && "$FBINK" -q -s 2>/dev/null
    else
        t "fw: skipped raw screen restore (geom/rot mismatch: saved ${_fr_ss}x${_fr_sr}@${_fr_srot:-?} vs live ${FB_STRIDE:-?}x${FB_ROWS:-?}@${FB_ROT:-?})"
    fi
    return 0
}

# 停框架时跟着停掉的任务：停之前在跑、现在没在跑的，逐个起回去（已经在跑的 start 会报错，无害）。
# #529：加上总时长上限（默认 FW_RESTORE_MAX=25 秒）与单次 10 秒超时，避免多个依赖服务卡住把“回 Kindle”拖成几分钟。
fw_restore_running() {
    [ -s $FWD/running0 ] || return 0
    now=" $(fw_running | tr '\n' ' ') "; n=0
    _fr_t0=$(_fw_now_s); _fr_max=${FW_RESTORE_MAX:-25}; _fr_rem=
    for s in $(cat $FWD/running0); do
        case "$now" in *" $s "*) continue ;; esac
        rm -f "/var/run/upstart/$s.restarts" "/var/local/upstart/$s.restarts" 2>/dev/null   # 我们起的，不算它崩溃重启
        echo $s >> $FWD/restored
        if [ $(( $(_fw_now_s) - _fr_t0 )) -ge $_fr_max ]; then
            _fr_rem="$_fr_rem $s"
            continue
        fi
        _fw_tmo 10 start "$s" >/dev/null 2>&1 && n=$((n + 1))
    done
    if [ -n "$_fr_rem" ]; then
        t "fw: restore budget (${_fr_max}s) reached, starting remaining services in background:$_fr_rem"
        ( cd / && for s in $_fr_rem; do _fw_tmo 10 start "$s" >/dev/null 2>&1; done ) </dev/null >/dev/null 2>&1 &
    fi
    t "fw: $n dependent kindle services restarted"
}

# 书库程序（KPPMainApp）“能接回主页请求了”要看两个属性：go 和 load。appmgrd 收到 start 以后先给它发 load；
# 只等 go 的话，load 还没注册上（比 go 晚约 1 秒），appmgrd 报 appmgrAppFailedFatal，Kindle 主页上弹英文
# “Application Error”，要用户点 CLOSE（走查 12-23：PW5 5.18.2 模拟器完全退出 4 次里 3 次）。
# 看到 go 之后再等 load，最多 $1 秒。可能有固件根本没有 load 这个属性：连着两次等不到就记下（$SYS/kpp-noload），以后不再等。
fw_kpp_load_wait() {
    _fkl_max=${1:-6}
    _fkl_n=$(cat "$SYS/kpp-noload" 2>/dev/null); case "$_fkl_n" in ''|*[!0-9]*) _fkl_n=0 ;; esac
    [ "$_fkl_n" -ge 2 ] && return 1
    _fkl_t0=$(_fw_now_s)
    while :; do
        if _fw_tmo 4 lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw load; then
            t "fw: kindle home app also answers load after $(( $(_fw_now_s) - _fkl_t0 ))s more"
            rm -f "$SYS/kpp-noload" 2>/dev/null
            return 0
        fi
        if [ $(( $(_fw_now_s) - _fkl_t0 )) -ge "$_fkl_max" ]; then
            echo $((_fkl_n + 1)) > "$SYS/kpp-noload" 2>/dev/null
            t "fw: kindle home app has no load property after ${_fkl_max}s (time $((_fkl_n + 1))), going on"
            return 1
        fi
        sleep 1
    done
}

# 回主页（kindle_home）发 start 之前记一笔：现在几点、Kindle 的系统日志有多少行、这次是哪种方式（keep / freeze / park / stop）。
# 回 Kindle 之后的后台检查（fw_home_check）只看这之后新出的行。方式要现在记：framework_start 结尾会把 $FWD 整个删掉，
# 后台检查那时再去读 $FWD/mode 是空的（走查 12-23：“更快”方式的计数因此从来没写上）。
# fw_home_mark0 在解冻书库之前先记一次行数：发 start 之前就弹出来的错误框（书库恰好在解冻后一两秒里死掉）也算在这次检查里。
fw_home_mark0() {
    _hm_n=$(wc -l < "${VD_MESSAGES:-/var/log/messages}" 2>/dev/null | tr -dc '0-9')
    echo "${_hm_n:-0}" > $W/home.n0 2>/dev/null
    return 0
}
fw_home_mark() {
    _hm_n=$(cat $W/home.n0 2>/dev/null | tr -dc '0-9'); rm -f $W/home.n0
    [ -n "$_hm_n" ] || _hm_n=$(wc -l < "${VD_MESSAGES:-/var/log/messages}" 2>/dev/null | tr -dc '0-9')
    _hm_m=$(cat $FWD/mode 2>/dev/null | tr -dc 'a-z'); [ -n "$_hm_m" ] || _hm_m=none
    # 第几次返回：后台检查动手之前核对这个编号，已经是更新的一次返回了就退出。不然在 Kindle 里停了半分钟又进 Android、
    # 两分钟内再回来时，上一次返回的第二遍检查会插进来，看到同样的日志，把书库再重启一遍（走查 12-23 复验）。
    _hm_g=$(cat $W/home.gen 2>/dev/null | tr -dc '0-9'); _hm_g=$(( ${_hm_g:-0} + 1 )); echo $_hm_g > $W/home.gen 2>/dev/null
    echo "$(_fw_now_s) ${_hm_n:-0} $_hm_m $_hm_g" > $W/home.mark 2>/dev/null
    echo "$_hm_m" > $W/home.mode 2>/dev/null      # fw_index_note 用：它跑的时候 $FWD 已经删了
    # fw_home_settle 用（home.mark 会被 fw_home_check 取走）：发 start 的时刻，和这一刻日志的行数
    _hm_n2=$(wc -l < "${VD_MESSAGES:-/var/log/messages}" 2>/dev/null | tr -dc '0-9')
    echo "$(_fw_now_s) ${_hm_n2:-0}" > $W/home.sent 2>/dev/null
    return 0
}
# 刚回 Kindle 就又进 Android：回主页的请求可能还没处理完（appmgrd 等书库答 GO，最多 10 秒）。这时把书库冻住 / 停掉，appmgrd 报
# “Timed out waiting for app to finish GO”并弹 “Application Error”，用户下次回 Kindle 才看到（12-15 以后的诊断包：KT6 3 次、PW6 1 次，
# 都是书库被冻住后 3–10 秒报的）。发 start 还不到 HOME_SETTLE_S（默认 12）秒：等够了再往下暂停 Kindle 界面。只影响“回来十来秒内又进去”。
fw_home_settle() {
    set -- $(cat $W/home.sent 2>/dev/null); rm -f $W/home.sent
    case "$1" in ''|*[!0-9]*) return 0 ;; esac
    _hs_t=$1; _hs_n=$2
    _hs_left=$(( ${HOME_SETTLE_S:-12} - ($(_fw_now_s) - _hs_t) ))
    [ "$_hs_left" -gt 0 ] 2>/dev/null && [ "$_hs_left" -le "${HOME_SETTLE_S:-12}" ] || return 0
    # 书库已经把这次回主页做完了就不用等：appmgrd 做完会在日志里记 “…KPPMainApp,state=STARTED”（GO_SENT 只是“发出去了”，
    # 超时正是卡在 GO_SENT 和 STARTED 之间）。诊断统计：66 次回主页里 64 次 1 秒内就做完，以前一律等满 12 秒是白等。
    # 日志里没有这一行的机器（没开信息级日志）照旧等满。
    _hs_log=${VD_MESSAGES:-/var/log/messages}
    _hs_done() {
        case "$_hs_n" in ''|*[!0-9]*) return 1 ;; esac
        _hs_c=$(wc -l < "$_hs_log" 2>/dev/null | tr -dc '0-9'); [ "${_hs_c:-0}" -lt "$_hs_n" ] 2>/dev/null && _hs_n=0
        tail -n +$((_hs_n + 1)) "$_hs_log" 2>/dev/null | grep -aq 'KPPMainApp,state=STARTED'
    }
    _hs_done && return 0
    t "fw: the Kindle home screen was requested only $(( ${HOME_SETTLE_S:-12} - _hs_left ))s ago: giving the library app up to ${_hs_left}s to finish before pausing it"
    while [ "$_hs_left" -gt 0 ]; do
        sleep 1; _hs_left=$((_hs_left - 1))
        _hs_done && { t "fw: the library app finished, going on"; return 0; }
    done
    return 0
}
# 关掉 Kindle 的一个提示框（不用模拟点击）。appmgrAppFailedFatal = “Application Error”，collectingDebugInfoAlert = 调试固件的“正在收集调试信息”。
fw_alert_hide() {
    _fw_tmo 4 lipc-set-prop com.lab126.pillow pillowAlert "{\"clientParams\":{\"alertId\":\"$1\",\"hide\":true}}" 2>/dev/null || true
}
# 把两种错误框都关掉，隔几秒再关一遍：框是 Kindle 那边异步弹的，日志里刚出现那一行时框可能还没画出来，
# 只关一次会关早（走查 12-23 复验：日志写着“关框”，截图里框还在——弹框和关框在同一秒）。
fw_alert_hide_both() {
    fw_alert_hide appmgrAppFailedFatal; fw_alert_hide collectingDebugInfoAlert
    sleep ${ALERT_HIDE_AGAIN:-5}
    fw_alert_hide appmgrAppFailedFatal; fw_alert_hide collectingDebugInfoAlert
}
# 书库程序现在是不是真的不行了（不是“只是慢”）：进程没了、被调试器停住（State 是 t / T，或者 gdb 在跑）、或者 5 秒内答不出 go。
fw_lib_stuck() {
    _ls_p=$(pidof KPPMainApp 2>/dev/null)
    [ -n "$_ls_p" ] || return 0
    pidof gdb >/dev/null 2>&1 && return 0
    for _ls_x in $_ls_p; do
        case "$(awk '/^State:/ { print $2; exit }' /proc/$_ls_x/status 2>/dev/null)" in t|T|Z) return 0 ;; esac
    done
    _fw_tmo 5 lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw go && return 1
    return 0
}
# 回到 Kindle 主页之后查书库程序有没有出事（走查 12-23，PW5 5.18.2）：
#   A. 书库被杀 / 卡死：“回 Kindle 更快”解冻后主线程要从压缩内存换页回来，卡十来秒，被它自带的卡死检测杀掉
#      （FREEZE DETECTED ON NATIVE THREAD）；appmgrd 报 GO 超时、卸载书库、弹错误框，主页空白三四分钟才自己恢复。
#      GO 超时在日志里有两种写法：“Timed out waiting for app to finish GO”（GO 送到了、没做完）和
#      “…app=com.lab126.KPPMainApp,property=go” / “property=go, publisher=com.lab126.KPPMainApp:Timed out…”（书库整个没应答）。
#      后一种有时只是慢、过几秒自己就好了，所以要再看一眼书库是不是真的不行了（fw_lib_stuck）才重启它。
#   B. 只是弹了框：appmgrd 发 load 时书库还没注册这个属性，“Application Error”留在主页上，书库本身随后正常。
# 判断只看 /var/log/messages 里解冻之后的新行（这时 lipc-probe 会答错甚至挂住、initctl status 全程都是 running，单看它们不可靠）。
# A：重启书库 → 等 go 和 load → 再发一次回主页 → 关掉两种框（只再发 start 无效，还会多弹一次）。一次返回只救一次。
#    “更快”方式（keep / freeze）下记一次数，满 KUI_FAST_FREEZE_MAX（默认 2）次写 $SYS/kui-fast.bad（libfreeze=…），下次进 Android 起
#    回到默认方式；用户在面板里重新选一次“更快”就清掉再试（settings.sh）。
# B：关掉两种框。
# 查两遍：发 start 后第 HOME_CHECK_AFTER（默认 25）秒一遍；没事的话第 HOME_CHECK_LATE（默认 150）秒再一遍——书库在十来秒时被杀、
# 转储一分多钟后才弹框的情况，第一遍看不到（走查：框就一直留着）。
# 在回 Kindle 之后的后台任务里跑；HOME_CHECK=0 关掉。
fw_home_check() {
    [ "${HOME_CHECK:-1}" != 0 ] || return 0
    _hc_log=${VD_MESSAGES:-/var/log/messages}
    set -- $(cat $W/home.mark 2>/dev/null); rm -f $W/home.mark
    case "$1$2" in ''|*[!0-9]*) return 0 ;; esac
    _hc_t0=$1; _hc_n0=$2; _hc_mode=$3; _hc_gen=$4
    for _hc_at in ${HOME_CHECK_AFTER:-25} ${HOME_CHECK_LATE:-150}; do
        while [ $(( $(_fw_now_s) - _hc_t0 )) -lt $_hc_at ]; do sleep 2; done
        [ -f "$W/fw/paused" ] && return 0                     # 这期间用户又进了 Android
        [ "$(cat $W/home.gen 2>/dev/null | tr -dc '0-9')" = "$_hc_gen" ] || return 0    # 已经是更新的一次返回：那一次有它自己的检查
        _hc_n1=$(wc -l < "$_hc_log" 2>/dev/null | tr -dc '0-9'); _hc_n1=${_hc_n1:-0}
        [ "$_hc_n1" -lt "$_hc_n0" ] 2>/dev/null && _hc_n0=0    # 日志轮转过：整份都算新的
        # “prop=load:”要写全：只写 load: 会把 tmd 的 “prop=request_download:Property not registered” 也算进去（走查 pw6 补测：
        # 回 Kindle 后被这行无关日志触发了一次“只关框”，而且 25 秒那遍查到就结束，150 秒的复查不做了）
        _hc_all=$(tail -n +$((_hc_n0 + 1)) "$_hc_log" 2>/dev/null | grep -a 'FREEZE DETECTED ON NATIVE THREAD\|Timed out waiting for app to finish GO\|app=com.lab126.KPPMainApp,property=go\|property=go, publisher=com.lab126.KPPMainApp\|received Aborted\|prop=load:Property not registered\|appmgrAppFailedFatal')
        # “Process PID: 11880 received Aborted”：转储服务的这一行里没有程序名（走查复验：按 KPPMainApp 去匹配抓不到），只有进程号。
        # 是书库的进程号（它这时多半还被调试器停着）才算数；别的程序崩了不关我们的事。
        _hc_ab=
        for _hc_p in $(printf '%s\n' "$_hc_all" | sed -n 's/.*Process PID: *\([0-9][0-9]*\) received Aborted.*/\1/p'); do
            case " $(pidof KPPMainApp 2>/dev/null) " in *" $_hc_p "*) _hc_ab=1 ;; esac
            [ "$(cat /proc/$_hc_p/comm 2>/dev/null)" = KPPMainApp ] && _hc_ab=1
        done
        _hc_new=$(printf '%s\n' "$_hc_all" | grep -a -v 'received Aborted')
        [ -n "$_hc_new$_hc_ab" ] && break
    done
    [ -n "$_hc_new$_hc_ab" ] || return 0
    _hc_kill=$_hc_ab
    case "$_hc_new" in
        # 卡死检测那一行（书库把自己杀了）：一定重启。GO 超时的两种写法：书库不在 / 停着 / 在转储 / 不答话才重启；它活着也答话时
        # 只是慢了一拍（走查 12-23 完整版“暂停”方式待 40 分钟后回来：报了 GO 超时、弹了框，书库本身是好的），重启反而让主页
        # 白等半分钟，只关框。之前模拟和自然发生的坏情形里书库都是被杀 / 停住的，仍然走重启。
        *"FREEZE DETECTED ON NATIVE THREAD"*) _hc_kill=1 ;;
        *"Timed out waiting for app to finish GO"*|*"property=go"*) fw_lib_stuck && _hc_kill=1 ;;
    esac
    if [ -n "$_hc_kill" ]; then
        t "home-check: the Kindle library app died or hung right after returning (freeze detection / GO timeout): restarting it"
        _hc_r0=$(_fw_now_s)
        _fw_tmo 40 initctl restart kppmainapp >/dev/null 2>&1 || _fw_tmo 40 start kppmainapp >/dev/null 2>&1 || true
        until _fw_tmo 4 lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw go || [ $(( $(_fw_now_s) - _hc_r0 )) -ge ${HOME_RESCUE_MAX:-70} ]; do sleep 2; done
        fw_kpp_load_wait 6 || true
        [ -f "$W/fw/paused" ] && return 0
        [ "$(cat $W/home.gen 2>/dev/null | tr -dc '0-9')" = "$_hc_gen" ] || return 0
        _fw_tmo 4 lipc-set-prop com.lab126.appmgrd start "app://com.lab126.KPPMainApp?view=KPP_HOME" 2>/dev/null || true
        sleep 2
        fw_alert_hide_both
        t "home-check: library app restarted and brought back to the front after $(( $(_fw_now_s) - _hc_r0 ))s"
        case "$_hc_mode" in keep|freeze)
            _hc_c=$(cat "$SYS/kui-fast.freeze" 2>/dev/null); case "$_hc_c" in ''|*[!0-9]*) _hc_c=0 ;; esac
            _hc_c=$((_hc_c + 1)); echo $_hc_c > "$SYS/kui-fast.freeze" 2>/dev/null
            if [ "$_hc_c" -ge "${KUI_FAST_FREEZE_MAX:-2}" ] && [ ! -f "$SYS/kui-fast.bad" ]; then
                echo "$(date '+%F %T') libfreeze=$_hc_c" > "$SYS/kui-fast.bad" 2>/dev/null
                t "home-check: fast return made the library app freeze $_hc_c times; this device goes back to the default way from the next start ($SYS/kui-fast.bad)"
            fi ;;
        esac
    else
        t "home-check: the home screen showed an error box but the library app is fine (it had not registered 'load' yet, or was only slow); closing the box"
        fw_alert_hide_both
    fi
    return 0
}

kindle_home() {
    # #529：按真实经过秒数封顶，所有 lipc/xrefresh 加超时保护；fw_cold_wait / fw_wait_ready 已超时时不再白等 3 分钟。
    # stop 模式下 fw_cold_wait 已经一步步等过了（FW_HOME_MAX 很小）：书库程序已经在了，这里不再干等
    if [ -n "${FW_HOME_MAX:-}" ]; then
        kh_max_s=$FW_HOME_MAX
    elif [ -n "$NOFW" ]; then
        if [ "${FW_READY_OK:-1}" = 0 ]; then kh_max_s=${KH_FAIL_MAX:-15}
        else kh_max_s=${KH_NOFW_MAX:-35}; fi
    else
        kh_max_s=${KH_MAX:-20}
    fi
    kh_t0=$(_fw_now_s); i=0
    if [ -f /etc/upstart/kppmainapp.conf ]; then
        until _fw_tmo 4 lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw go || [ $(( $(_fw_now_s) - kh_t0 )) -ge $kh_max_s ]; do sleep 1; i=$((i + 1)); done
        # 到了上限还没有 go，但书库程序的任务在跑（正在冷启动，比如刚被 upstart 重新拉起）：再等一等，最多到 KH_GO_MAX（默认 60 秒）。
        # 以前到 20 秒就直接发 start，load 还没注册，主页弹 “Application Error”（走查 12-23 复现：上限 20 秒 1 次就弹，
        # 放宽到 60 秒 2 次都没弹，实际等了 26–27 秒）。任务没在跑（书库根本起不来）时不多等。
        if [ $(( $(_fw_now_s) - kh_t0 )) -ge $kh_max_s ] && [ $kh_max_s -lt ${KH_GO_MAX:-60} ] && _fw_tmo 3 initctl status kppmainapp 2>/dev/null | grep -q "start/"; then
            kh_max_s=${KH_GO_MAX:-60}
            t "fw: kindle home app is still starting after $(( $(_fw_now_s) - kh_t0 ))s, waiting up to ${kh_max_s}s for it"
            until _fw_tmo 4 lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw go || [ $(( $(_fw_now_s) - kh_t0 )) -ge $kh_max_s ]; do sleep 1; i=$((i + 1)); done
        fi
        # go 等到了（没超时）才接着等 load；超时的情况下面照旧直接发
        if [ $(( $(_fw_now_s) - kh_t0 )) -lt $kh_max_s ]; then fw_kpp_load_wait ${KH_LOAD_MAX:-6} || true; fi
    else
        # 5.16 以前的固件（PW2 5.12、Voyage 5.13）没有 KPPMainApp，书库是 Java 框架里的 booklet：等框架报“已启动”。
        # 以前在这里干等 KPPMainApp，每次返回 Kindle 都白等满 1 / 3 分钟（pw2-5122 模拟器）。
        until [ "$(_fw_tmo 4 lipc-get-prop com.lab126.kaf frameworkStarted 2>/dev/null)" = 1 ] || [ $(( $(_fw_now_s) - kh_t0 )) -ge $kh_max_s ]; do sleep 1; i=$((i + 1)); done
    fi
    t "fw: kindle home after $(( $(_fw_now_s) - kh_t0 ))s ($i probes, limit ${kh_max_s}s)"
    _fw_tmo 4 lipc-set-prop com.lab126.pillow disableEnablePillow enable 2>/dev/null || true
    if [ -f /etc/upstart/kppmainapp.conf ]; then
        [ -n "$NOFW" ] && sleep 2
        fw_home_mark
        _fw_tmo 4 lipc-set-prop com.lab126.appmgrd start "app://com.lab126.KPPMainApp?view=KPP_HOME" 2>/dev/null || true
        # KPW4 5.18.1 cold-start guard: KPPMainApp may register on LIPC slightly before its home view is painted,
        # leaving a blank white screen after force-exit. Re-nudge KPP_HOME + full e-ink refresh once after 3s.
        if [ -n "$NOFW" ]; then
            ( sleep 3; _fw_tmo 4 lipc-set-prop com.lab126.appmgrd start "app://com.lab126.KPPMainApp?view=KPP_HOME" >/dev/null 2>&1 || true; sleep 1; [ -x "$FBINK" ] && _fw_tmo 3 "$FBINK" -q -s >/dev/null 2>&1 || true ) </dev/null >/dev/null 2>&1 &
        fi
    else
        _fw_tmo 4 lipc-set-prop com.lab126.appmgrd start "app://com.lab126.booklet.home" 2>/dev/null || true
    fi
    sleep 1
    _fw_tmo 4 lipc-set-prop com.lab126.pillow disableEnablePillow enable 2>/dev/null || true
    command -v xrefresh >/dev/null 2>&1 && _fw_tmo 3 env DISPLAY=:0 xrefresh 2>/dev/null || true
}

# Kindle 界面冷启动（stop 模式）时的等待画面：方块风格。进度不再按“一分钟”估时间（以前的秒表到 95% 就停住，
# 老机型冷启动要几分钟，用户看着 85% / 95% 一动不动以为死机了：#143 K7、#116 K8），由 fw_cold_wait 按真实走到的那一步画。
fw_fast_hint_ok() {
    [ "${FAST_HINT:-1}" != 0 ] || return 1
    case "${KINDLE_UI:-auto}" in keep|freeze|normal|pause|park) return 1 ;; esac
    [ ! -f "$SYS/kui-fast.bad" ] || return 1
    _ffh_m=$(awk '/^MemTotal:/{print $2; exit}' "${VD_MEMINFO:-/proc/meminfo}" 2>/dev/null)
    [ "${_ffh_m:-0}" -gt 350000 ] 2>/dev/null
}
fw_wait_screen() {
    FW_DRAW=
    type vp_begin >/dev/null 2>&1 && [ -n "$FBINK" ] || return 1
    VP_STATUS=
    # 用户正盯着等的这一屏上提示有“更快”的选项（KV 模拟器 2026-12-22：默认方式 58–72 秒，“更快”8–17 秒）。只在面板里有这个
    # 选项（内存 > 350 MB）、现在没开、也没有因为吃不消被自动退回过（kui-fast.bad）的机器上显示。FAST_HINT=0 不显示。
    _fws_foot="很久没回来：长按电源键约 15 秒重启 Kindle（书和设置不会丢）"
    if fw_fast_hint_ok; then
        _fws_foot="想少等：下次进来后，在下拉面板把“回 Kindle：省内存”点成“回 Kindle：更快”
$_fws_foot"
    fi
    vp_begin "正在恢复 Kindle 界面" "BACK TO KINDLE" "Android 已经停了，Kindle 自己的界面在重新启动" \
        "$_fws_foot" "" "$FBINK"
    [ "$VP_MODE" = fb ] || return 1
    # 这一屏内容固定：第二次起直接用存下的那一帧（progress.sh vp_cache_*），少和正在冷启动的 Kindle 框架抢 CPU。SCREEN_CACHE=0 关掉
    _fws_c=$VP_CACHE_DIR; VP_CACHE_DIR=; [ "${SCREEN_CACHE:-1}" != 0 ] && [ -n "$VD" ] && VP_CACHE_DIR=$VD/cache/vp
    _fws_t0=$(cut -d' ' -f1 /proc/uptime 2>/dev/null)
    VP_HEAD="请稍候"; vp_show
    VP_CACHE_DIR=$_fws_c
    t "fw: wait screen $([ -n "$VP_CACHE_HIT" ] && echo "from cache" || echo "drawn") in $(awk -v a="$_fws_t0" '{printf "%.1f", $1 - a}' /proc/uptime 2>/dev/null) s"
    vp_step kindle "第 1 步（共 4 步）：$(fw_cold_label 1)" ""
    FW_DRAW=1
    return 0
}
# 冷启动的四步（都是 Kindle 自己做的，我们只看它走到哪了）：
#   1 框架进程（cvm）起来  2 框架加载完（com.lab126.kaf 的 frameworkStarted = 1，powerd 也看这个）
#   3 upstart 起书库程序（kppmainapp 任务）  4 书库程序能回答（lipc 上有 go）——之后它自己画主页。
# 5.16 以前的固件没有书库程序：第 2 步做完书库（Java 里的 booklet）就自己出来了。
fw_cold_label() {
    case "$1" in
        1) echo "启动 Kindle 框架" ;; 2) echo "Kindle 框架加载中" ;; 3) echo "启动书库程序" ;; *) echo "书库程序画主页" ;;
    esac
}
# 冷启动的情况也写一份到 USB 存储里（$VD/logs/kindle-return.log）：stop.sh 的日志在 /tmp，用户卡住以后长按重启就没了（#116）
fw_rlog() {
    _rl="$VD/logs/kindle-return.log"
    mkdir -p "$VD/logs" 2>/dev/null || return 0
    [ -f "$_rl" ] && [ "$(wc -c < "$_rl")" -gt 65536 ] 2>/dev/null && { tail -c 32768 "$_rl" > "$_rl.tmp" 2>/dev/null && mv -f "$_rl.tmp" "$_rl" 2>/dev/null; }
    echo "[$(date '+%m-%d %H:%M:%S') up=$(cut -d' ' -f1 /proc/uptime)] $*" >> "$_rl" 2>/dev/null
    return 0
}
# 等 Kindle 界面冷启动完（stop 模式）。每 2 秒看一次它走到第几步，画面上的进度跟着真实的步骤走（每一步里按经验时长慢慢涨，
# 永远到不了下一步的起点），已用时间一直在走；超过平常的时长就在画面上说明。
# 卡住时自救（以前只会一直等，#116 K8 卡了 15 分钟只能长按重启）：
#   - 框架任务根本没在跑（start 失败 / 被叫停）：90 秒后再 start 一次；
#   - 框架进程在、FW_COLD_RESTART 秒（默认 300，256 MB 机型 420）还没加载完：restart framework 一次（Kindle 自己崩溃重启也是这么做的）；
#   - 总共 FW_COLD_MAX 秒（默认 600，256 MB 机型 720）还没好：放弃，画面上请用户长按电源键重启，返回 1。
# 书库程序 / 主页是 Kindle 自己起、自己画的：走到第 3 步（5.16 以前的固件第 2 步）以后就不再往屏幕上画东西，免得画到主页上。
fw_cold_wait() {
    FW_READY_OK=0
    fcw_t0=$(_fw_now_s); fcw_ph=0; fcw_pt=$fcw_t0; fcw_rs=; fcw_st=; fcw_kst=; fcw_kpp=; fcw_drawn=1
    [ -f /etc/upstart/kppmainapp.conf ] && fcw_kpp=1
    # 256 MB 的机型（KT2 / PW2）冷启动本来就慢，自救和放弃都晚一些
    if [ "$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)" -lt 350000 ] 2>/dev/null; then fcw_max=${FW_COLD_MAX:-720}; fcw_rsat=${FW_COLD_RESTART:-420}
    else fcw_max=${FW_COLD_MAX:-600}; fcw_rsat=${FW_COLD_RESTART:-300}; fi
    # 冷启动这一分钟左右 CPU 最低频率拉到最高（性能数据 12-22：512 MB 机型回 Kindle 中位 68 秒，其中约 57 秒在等 Kindle 的 Java 框架
    # 冷启动）。用现成的 wake_boost：到点自己恢复；主页出来（第 5 步）就提前恢复。FW_COLD_BOOST_MS=0 关掉。
    case "${FW_COLD_BOOST_MS:-75000}" in
        ''|0|*[!0-9]*) ;;
        *) if type wake_boost >/dev/null 2>&1; then
               # 不用“变量=值 函数”的写法：老 busybox 上这种临时赋值在函数返回后留不留不一定
               _fcw_wbs=${WAKE_BOOST_MS:-}; WAKE_BOOST_MS=${FW_COLD_BOOST_MS:-75000}; wake_boost; WAKE_BOOST_MS=$_fcw_wbs
           fi ;;
    esac
    fw_rlog "return to kindle: framework cold start begins (mem avail $(awk '/^MemAvailable:/{print int($2/1024)}' /proc/meminfo 2>/dev/null) MB, load $(cut -d' ' -f1-3 /proc/loadavg))"
    # 等的这一分钟里少跟 Kindle 的框架抢 CPU（这些老机型是单核）：方格和文字至少隔 FW_COLD_DRAW_S（10）秒才画一次（已用时间
    # 照样在走，看得出没死机；进了新的一步照样马上画）；每 FW_COLD_POLL_S（3，以前 2）秒探一次走到第几步，框架进程还没起来时
    # 不去问它（问了只是白等超时）。
    fcw_poll=${FW_COLD_POLL_S:-3}; case "$fcw_poll" in ''|0|*[!0-9]*) fcw_poll=3 ;; esac
    fcw_draw=${FW_COLD_DRAW_S:-10}; case "$fcw_draw" in ''|*[!0-9]*) fcw_draw=10 ;; esac
    _fcw_vmin=${VP_MIN:-}; _fcw_vcmin=${VP_CMIN:-}; VP_MIN=$fcw_draw; VP_CMIN=$fcw_draw
    fw_rlog "wait loop: poll every ${fcw_poll}s, redraw at most every ${fcw_draw}s"
    while :; do
        fcw_now=$(_fw_now_s); fcw_e=$((fcw_now - fcw_t0))
        fcw_p=1
        pidof cvm >/dev/null 2>&1 && fcw_p=2
        [ $fcw_p -ge 2 ] && [ "$(_fw_tmo 3 lipc-get-prop com.lab126.kaf frameworkStarted 2>/dev/null)" = 1 ] && fcw_p=3
        if [ -n "$fcw_kpp" ]; then
            _fw_tmo 3 initctl status kppmainapp 2>/dev/null | grep -q "start/" && fcw_p=4
            [ $fcw_p -ge 4 ] && _fw_tmo 3 lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw go && fcw_p=5
        elif [ $fcw_p -ge 3 ]; then fcw_p=5; fi
        if [ $fcw_p -gt $fcw_ph ]; then
            fcw_ph=$fcw_p; fcw_pt=$fcw_now
            t "fw: cold start reached step $fcw_p after ${fcw_e}s"
            fw_rlog "step $fcw_p after ${fcw_e}s"
        fi
        if [ $fcw_ph -ge 5 ]; then FW_READY_OK=1; FW_COLD_SECS=$fcw_e; fw_rlog "kindle library up after ${fcw_e}s"; type wake_boost_heal >/dev/null 2>&1 && wake_boost_heal force; VP_MIN=$_fcw_vmin; VP_CMIN=$_fcw_vcmin; return 0; fi
        # 第 3 步：书库程序本该由 upstart 在 framework_ready 之后自己起。框架加载完 20 秒、framework_setup 也做完了还没起：自己起
        # （同 host/k49：不能比登录服务早起，否则主页显示“欢迎使用 Kindle”的未注册界面，所以要等框架真的好了）
        if [ -n "$fcw_kpp" ] && [ $fcw_ph -eq 3 ] && [ -z "$fcw_kst" ] && [ $((fcw_now - fcw_pt)) -ge 20 ] \
           && grep -qx kppmainapp $FWD/stopped 2>/dev/null && ! _fw_tmo 3 initctl status framework_setup 2>/dev/null | grep -q "start/"; then
            fcw_kst=1; t "fw: library app not started by upstart 20 s after the framework came up: starting it"
            fw_rlog "library app not started by upstart: starting it"
            ( _fw_tmo 15 start kppmainapp >/dev/null 2>&1 & )
        fi
        if [ $fcw_ph -le 1 ] && [ -z "$fcw_st" ] && [ $fcw_e -ge 90 ] && ! _fw_tmo 3 initctl status framework 2>/dev/null | grep -q "start/"; then
            fcw_st=1; t "fw: framework job not running 90 s after start: starting it again"
            fw_rlog "framework job not running after 90 s ($(_fw_tmo 3 initctl status framework 2>&1 | head -1)): start again"
            rm -f /var/run/upstart/framework.restarts /var/local/upstart/framework.restarts 2>/dev/null
            ( _fw_tmo 15 start framework >/dev/null 2>&1 & )
        fi
        if [ $fcw_ph -le 2 ] && [ -z "$fcw_rs" ] && [ $fcw_e -ge $fcw_rsat ]; then
            fcw_rs=1; t "fw: framework still not up after ${fcw_e}s: restarting it once"
            fw_rlog "framework not up after ${fcw_e}s (cvm $(pidof cvm 2>/dev/null), $(_fw_tmo 3 initctl status framework 2>&1 | head -1)): restart framework"
            rm -f /var/run/upstart/framework.restarts /var/local/upstart/framework.restarts 2>/dev/null
            ( _fw_tmo 15 restart framework >/dev/null 2>&1 || { _fw_tmo 10 stop framework >/dev/null 2>&1; _fw_tmo 15 start framework >/dev/null 2>&1; } ) </dev/null >/dev/null 2>&1 &
        fi
        fcw_e=$(( $(_fw_now_s) - fcw_t0 ))
        if [ $fcw_e -ge $fcw_max ]; then
            t "fw: kindle ui still not up after ${fcw_e}s (step $fcw_ph): giving up the wait"
            fw_rlog "gave up after ${fcw_e}s at step $fcw_ph"
            [ -n "$FW_DRAW" ] && vp_progress 99 "Kindle 界面还没有回来（第 $fcw_ph 步）" "请长按电源键约 15 秒重启 Kindle（书和设置不会丢）" force
            FW_READY_OK=0; FW_COLD_SECS=$fcw_e; VP_MIN=$_fcw_vmin; VP_CMIN=$_fcw_vcmin; return 1
        fi
        # 画面：书库程序开始起（第 3 步；老固件第 2 步之后就是主页）以后不再画
        if [ -n "$FW_DRAW" ]; then
            if [ $fcw_ph -ge 4 ] || { [ -z "$fcw_kpp" ] && [ $fcw_ph -ge 3 ]; }; then
                FW_DRAW=
            else
                # 每一步的起点和经验时长（秒）：1 框架进程 0% / 15 s，2 框架加载 10% / 60 s，3 书库程序 75% / 20 s
                case $fcw_ph in 1) fcw_b=0; fcw_n=10; fcw_x=15 ;; 2) fcw_b=10; fcw_n=75; fcw_x=60 ;; *) fcw_b=75; fcw_n=95; fcw_x=20 ;; esac
                fcw_d=$((fcw_now - fcw_pt))
                fcw_pc=$(( fcw_b + (fcw_n - fcw_b - 1) * fcw_d / (fcw_d + fcw_x) ))
                fcw_step=$fcw_ph; [ $fcw_step -gt 3 ] && fcw_step=4
                fcw_l2="已用 $(vp_mmss $fcw_e)"
                if [ -n "$fcw_rs" ]; then fcw_l2="$fcw_l2 · Kindle 界面没有响应，已让它重新启动"
                elif [ $fcw_e -ge 120 ]; then fcw_l2="$fcw_l2 · 比平常慢（内存小的机型要几分钟），请再等等"
                else fcw_l2="$fcw_l2 · 一般一分钟左右"; fi
                # 进了新的一步：整块步骤框重画一次（Kindle 的框架起来时会把屏幕刷白 / 画自己的开机画面，只补几行字会看不全）
                if [ "${fcw_drawn:-0}" != $fcw_step ]; then
                    fcw_drawn=$fcw_step
                    vp_step kindle "第 $fcw_step 步（共 4 步）：$(fw_cold_label $fcw_step)" "$fcw_l2"
                    VP_CELLS=-1
                fi
                vp_progress $fcw_pc "第 $fcw_step 步（共 4 步）：$(fw_cold_label $fcw_step)" "$fcw_l2"
            fi
        fi
        sleep $fcw_poll
    done
}
framework_paused() { [ -f $FWD/paused ]; }

# 为 USB 大容量存储“按住”volumd（S24 / 反馈 #456，KPW4 5.10.2）：没有 MTP 的老固件上，电脑枚举 USB（hal 的 usbConfigured）
# 以后 volumd 等约 1 秒就卸下整个 /mnt/base-us 交给电脑。系统盘还挂着（冻结的 Android、停止流程还没卸完）时，它卸 vfat 卸不干净，
# 系统盘的 loop 被留在一棵摘下来的挂载树上，以后每次启动都报“系统盘被占用”。为 USB 停 Android 的流程（冻结时插线、切换到 USB 传输、
# 插着电脑回 Kindle）先 SIGSTOP volumd 并写下 $W/usb.hold（内容是这次停止的负责进程），系统盘卸完再放开（stop.sh 结尾 usb_hold_release）。
# 按住期间 framework_start 不唤醒 volumd、userstore_check 不把它当“停着没恢复”；负责进程已经不在（停止流程崩了）时一律不算按住，
# volumd 照常唤醒，不会让 Kindle 的 USB 一直不通。
usb_hold_active() {
    [ -f $W/usb.hold ] || return 1
    _uh_p=; read -r _uh_p _ < $W/usb.hold 2>/dev/null
    [ -n "$_uh_p" ] && kill -0 "$_uh_p" 2>/dev/null
}
usb_hold_volumd() { # <负责进程>
    killall -STOP volumd 2>/dev/null
    echo "${1:-$$}" > $W/usb.hold 2>/dev/null
}
usb_hold_release() { # [原因]
    [ -f $W/usb.hold ] || return 0
    rm -f $W/usb.hold
    killall -CONT volumd 2>/dev/null
    t "usb: volumd resumed${1:+ ($1)}: Kindle can export the user store now"
}

# 停书库程序（KPPMainApp）。它收到 SIGTERM 后自己有一套退出流程，最后打 "main() returns"；之后只剩 C++ 的析构，
# 在固件 5.19.5 上其中清理 CurlHandleContainer 时经常段错误（PW6 测试机 的系统日志："main() returns" → 0.4 秒后
# "Cleaning up CurlHandleContainer" → stackdumpd "received Segmentation fault"）：stackdumpd 收集堆栈、写 core，dmcc 再打出
# 约 3.6 MB 的 KPPMainAppV2_*_crash_*.tgz / .txt 放进书库；进程要等收集完才退出，停它要 4–6.4 秒（不崩时 0.7 秒）。
# 不是我们停得不对（pillow / awesome 当时都还正常），是它自己退出路径上的错；5.20.2（测试机）上 3.6 秒正常退出。
# 老机型同样：PW3 5.16.2 模拟器 "main() returns" 之后 SIGABRT，stackdumpd + dmcc 花约 19 秒写 KPPMainAppV2_*_crash_*（正赶上 Android 开机抢 CPU）；
# PW4 5.18.1 打这一行后正常退出。5.16 以前的固件（PW2 5.12、Voyage 5.13）没有 KPPMainApp，不走这里。
# 所以：照常 `stop kppmainapp`（upstart 记下“要停”，不会 respawn），盯着系统日志，它的 "main() returns" 一出现
# （应用层的保存 / 关闭已经做完）就直接 SIGKILL，不给它走到崩溃的那段析构；先删掉 upstart 任务的标记文件，
# 让 KPPMainAppCrashRecovery 当成正常退出（它看标记文件判断是否崩溃循环）。日志里看不到这一行（别的固件 / 日志位置不同）
# 就和以前一样等它自己退出，最多 10 秒。
fw_stop_kpp() {
    kp=$(pidof KPPMainApp 2>/dev/null | cut -d' ' -f1)
    ff=$(sed -n 's/^env KPPMAINAPP_FLAG_FILE=//p' /etc/upstart/kppmainapp.conf 2>/dev/null | head -1)
    ( stop kppmainapp >/dev/null 2>&1 ) & sp=$!
    i=0; how=exit
    while kill -0 $sp 2>/dev/null && [ $i -lt 200 ]; do
        if [ "$how" = exit ] && [ -n "$kp" ] && kill -0 "$kp" 2>/dev/null && \
           tail -n 40 /var/log/messages 2>/dev/null | grep -q "\[$kp\].*main() returns"; then
            [ -n "$ff" ] && rm -f "$ff"
            kill -9 "$kp" 2>/dev/null && how="killed after main() returned"
        fi
        usleep 50000; i=$((i + 1))
    done
    t "fw: library app stopped before pausing the window manager ($((i * 50)) ms, $how)"
}

# Kindle 开机卡在树的画面（2026-11-21，社区“装完微信读书看了一会就无限重启卡大树”排查，KT6 5.20.2 模拟器复现）：
# 5.18.6 起的新固件，/etc/upstart/system_setup.conf 的 pre-start 里有一句 `platformmetricsd-send-notification reboot reboot`。
# 指标守护进程 platformmetricsd 没在跑（它挂在 lab126 后面，开机早期本来就没起来；停掉 / 冻住 Kindle 界面时也收不到）时，
# 每条通知追加到 /var/local/platform-metrics/pending-notifications，等它起来再取走。这个文件超过 64 KB（libplatformmetrics 的
# 上限 65536）以后这个命令就退出 255 -> system_setup 起不来 -> 没有 dbus / lab126 / X / 框架，platformmetricsd 也就永远起不来
# 把文件取走：每次开机都停在开机画面，Kindle 自己出不来（/var/local 不在 USB 盘里，用户也删不了）。
# 文件里是 Kindle 自己的遥测（各进程的 lipc 调用失败计数等），不是用户数据。超过 32 KB 就只留最新的约 16 KB（整行）。
PM_PENDING=${PM_PENDING:-/var/local/platform-metrics/pending-notifications}
pm_pending_guard() {
    [ -f "$PM_PENDING" ] && [ ! -L "$PM_PENDING" ] || return 0
    pg_sz=$(wc -c < "$PM_PENDING" 2>/dev/null | tr -d ' ')
    [ "${pg_sz:-0}" -gt 32768 ] 2>/dev/null || return 0
    # 新内容写回原文件（cat >：属主 / 权限不变，platformmetricsd 用 framework 用户写它）；去掉截断处不完整的第一行
    tail -c 16384 "$PM_PENDING" 2>/dev/null | sed 1d > "$PM_PENDING.vd" 2>/dev/null && cat "$PM_PENDING.vd" > "$PM_PENDING" 2>/dev/null
    rm -f "$PM_PENDING.vd"
    t "kindle: $PM_PENDING was $pg_sz bytes (over 64 KB the Kindle hangs at the boot logo): kept the newest $(wc -c < "$PM_PENDING" | tr -d ' ') bytes"
    return 0
}
# 回到 Kindle 以后让 Kindle 的索引服务（scanner）认识 Android 运行期间 documents 里的变化（完整版 #146 #147；Mini #183 / #506 / #538）。
# 以前用 find -newer docs.mark 且任意 1 个文件消失就 doFullScan 1：
#   1. vfat 无时区概念，电脑拷入的书 mtime 常比 Kindle 时钟快数小时（未来时间戳），find -newer 每次退出都会把整库几十上百本书误判为新书触发 doFullScan 1；
#   2. 任意 1 个文件消失（含瞬态文件）或 fw_tidy_crash 挪走 1 个 *_crash_* 文件就 doFullScan 1，导致 PW3 等机型退出后持续重建索引、耗尽电量。
# 现在：暂停 Kindle 界面时后台拍一份 (mtime|size|path) 文件指纹快照（fw_docs_mark -> docs.snap）；回来时再拍一份当前快照做精确差集：
#   - 未来时间戳或时钟跳变但未改动的文件 (mtime, size) 完全不变，diff 为 0；
#   - 新增 / 修改 / 删除合计 <= 100 个时全部走单文件 reScanFile，绝不触发整库 doFullScan 1；
#   - 仅当真正批量变动 > 100 个文件时才回退 doFullScan 1。没有任何变化就什么都不做。
fw_docs_snap() { # <base_dir> <out_file>
    _fds_b=$1; _fds_o=$2
    [ -d "$_fds_b/documents" ] || { : > "$_fds_o" 2>/dev/null; return 0; }
    _fds_fmt=
    if stat -c '%Y|%s|%n' /dev/null >/dev/null 2>&1; then _fds_fmt=gnu
    elif stat -f '%m|%z|%N' /dev/null >/dev/null 2>&1; then _fds_fmt=bsd; fi
    (
        cd "$_fds_b" 2>/dev/null || exit 1
        if [ "$_fds_fmt" = gnu ]; then
            find documents -type f -exec stat -c '%Y|%s|%n' {} + 2>/dev/null
        elif [ "$_fds_fmt" = bsd ]; then
            find documents -type f -exec stat -f '%m|%z|%N' {} + 2>/dev/null
        else
            find documents -type f 2>/dev/null | sed 's/^/0|0|/'
        fi
    ) | awk -F'|' '
        NF >= 3 {
            p = substr($0, length($1) + length($2) + 3)
            if (p ~ /\.sdr\// || p ~ /\/\./ || p ~ /\.(part|partial|tmp|lck|lock|bak|journal)$/ || p ~ /\.tmp\./ || p ~ /~$/) next
            print $1 "|" $2 "|" p
        }
    ' > "$_fds_o" 2>/dev/null
    return 0
}
fw_docs_mark() {
    _fdm_base=${FW_DOCS_BASE:-/mnt/base-us}
    rm -f "$W/docs.list" "$W/docs.list.t" "$W/docs.snap" "$W/docs.snap.t"
    : > "$W/docs.mark" 2>/dev/null || return 0
    ( fw_docs_snap "$_fdm_base" "$W/docs.snap.t" && mv -f "$W/docs.snap.t" "$W/docs.snap" ) </dev/null >/dev/null 2>&1 &
    return 0
}
# 回到 Kindle 以后的自检（#227 回 Kindle 后点不动、#545 回 Kindle 加载不出来）：进 Android 时我们会暂停（SIGSTOP）Kindle 的窗口管理器、
# 书库程序等；回来时某一步没走到，它们就一直停着，界面看着在、点什么都没反应。回来 10 秒后看一眼：这几个进程谁还停着就放开，记一行。
# Android 又起来了（$FWD/paused 在）就不动。只做这一件确定无害的事，不去猜画面对不对。
fw_return_check() {
    [ -f "$FWD/paused" ] && return 0
    _rc_n=0
    for _rc_name in awesome JunoStatusBarDriver KPPMainApp pillowd cvm; do
        for _rc_p in $(pidof $_rc_name 2>/dev/null); do
            _rc_l=; read -r _rc_l 2>/dev/null < /proc/$_rc_p/stat || continue
            _rc_s=${_rc_l##*) }; _rc_s=${_rc_s%% *}
            [ "$_rc_s" = T ] || continue
            kill -CONT $_rc_p 2>/dev/null
            _rc_n=$((_rc_n + 1))
            t "return-check: $_rc_name ($_rc_p) was still stopped after returning to Kindle, continued"
        done
    done
    [ $_rc_n = 0 ] || t "return-check: $_rc_n Kindle UI process(es) had been left stopped"
    return 0
}
# 回到 Kindle 以后要给 Kindle 的扫描服务（scanner）发“重扫这个文件”：它是跟着框架一起起回来的，冷启动时比界面晚不少。
# 以前回来 10 秒就发，scanner 还没注册到总线上，请求全部失败（2026-12-22 KV 模拟器实测：每次 4–6 条全是 ServiceUnknown）。
# 先等它能回答（最多 $1 秒，每 3 秒看一次）；一直等不到就照旧往下走。
fw_scanner_wait() {
    _fsw_max=${1:-90}; _fsw_t0=$(_fw_now_s)
    while :; do
        _fw_tmo 4 lipc-probe com.lab126.scanner 2>/dev/null | grep -q 'reScanFile\|doFullScan' && { t "fw: kindle scanner answering after $(( $(_fw_now_s) - _fsw_t0 ))s"; return 0; }
        [ $(( $(_fw_now_s) - _fsw_t0 )) -ge "$_fsw_max" ] && { t "fw: kindle scanner still not answering after ${_fsw_max}s, sending the rescans anyway"; return 1; }
        sleep 3
    done
}
# Kindle 书库数据库（cc.db：书、收藏夹、上次阅读时间）。框架每次启动时先清空里面的 DBOK 表（“标成坏的”），表结构检查 / 升级完才写回一行；
# 正好在这中间把框架停掉，标记就一直是坏的，下次可能被当成坏库重建，收藏夹和阅读记录全没（#851，KPW4 重启后丢收藏夹）。
# 停 Kindle 界面之前先等它写完（最多 10 秒；查不了就不等）。另外记一行收藏夹数量（只有数字），前后一比就知道是哪一步少的。
fw_ccdb_q() { _fw_tmo 3 sqlite3 "${FW_CC_DB:-/var/local/cc.db}" "$1" 2>/dev/null; }
fw_ccdb_count() { fw_ccdb_q "select count(distinct i_collection_uuid)||' collections, '||count(*)||' books in them' from Collections"; }
fw_ccdb_wait() {
    command -v sqlite3 >/dev/null 2>&1 && [ -f "${FW_CC_DB:-/var/local/cc.db}" ] || return 0
    _cw_i=0
    while [ "$(fw_ccdb_q 'select count(*) from DBOK')" = 0 ]; do
        [ $_cw_i -ge ${FW_CCDB_MAX:-20} ] && { t "fw: !!! library database still marked not ready, going on"; break; }
        _cw_i=$((_cw_i + 1)); usleep 500000 2>/dev/null || sleep 1
    done
    [ $_cw_i = 0 ] || t "fw: waited for the library database to become ready ($_cw_i checks)"
    _cw_n=$(fw_ccdb_count); [ -z "$_cw_n" ] || t "fw: library before pausing: $_cw_n"
    return 0
}
# Kindle 自己的黑夜模式（#846）：窗口管理器的 epdcMode=Y8INV，屏幕控制器把送去的画面整个反过来。带着它进 Android，白天模式就成了黑底，
# 打开 Android 的夜间模式反而变白底。暂停界面前切回 Y8、记个号（要在冻住 awesome 之前），回 Kindle 时还原。
fw_night_off() {
    [ "$(_fw_tmo 3 lipc-get-prop com.lab126.winmgr epdcMode 2>/dev/null)" = Y8INV ] || return 0
    : > "$FWD/epdc.inv"
    if _fw_tmo 5 lipc-set-prop com.lab126.winmgr epdcMode Y8 2>/dev/null; then t "fw: Kindle dark mode switched off while Android runs"
    else t "fw: !!! Kindle dark mode could not be switched off, colours may be inverted in Android"; fi
    return 0
}
fw_night_restore() {
    [ -f "$FWD/epdc.inv" ] || return 0
    _fw_tmo 5 lipc-set-prop com.lab126.winmgr epdcMode Y8INV 2>/dev/null && t "fw: Kindle dark mode back on" || t "fw: !!! Kindle dark mode could not be restored"
    rm -f "$FWD/epdc.inv"
    return 0
}
fw_docs_rescan() { # W dm0 dm1（回来以后脱离出来的那个子 shell 里跑）
    fdr_w=$1; fdr_full=
    _fdr_base=${FW_DOCS_BASE:-/mnt/base-us}
    if [ ! -f "$fdr_w/docs.mark" ] && [ ! -f "$fdr_w/docs.snap" ]; then
        rm -f "$fdr_w/docs.list" "$fdr_w/docs.list.t" "$fdr_w/docs.snap" "$fdr_w/docs.snap.t" "$fdr_w/docs.snap.now" "$fdr_w/docs.new" "$fdr_w/docs.gone"
        fw_index_note 0 0 ""
        return 0
    fi
    : > "$fdr_w/docs.new" 2>/dev/null
    : > "$fdr_w/docs.gone" 2>/dev/null
    fdr_n=0; fdr_gone_n=0; fdr_c=0; fdr_sample=
    if [ -f "$fdr_w/docs.snap" ]; then
        fw_docs_snap "$_fdr_base" "$fdr_w/docs.snap.now"
        awk -F'|' '
            NR == FNR {
                if (NF >= 3) {
                    p = substr($0, length($1) + length($2) + 3)
                    old[p] = $1 "|" $2
                }
                next
            }
            NF >= 3 {
                p = substr($0, length($1) + length($2) + 3)
                sig = $1 "|" $2
                seen[p] = 1
                if (!(p in old) || old[p] != sig) print "NEW|" p
            }
            END {
                for (p in old) {
                    if (!(p in seen)) print "GONE|" p
                }
            }
        ' "$fdr_w/docs.snap" "$fdr_w/docs.snap.now" 2>/dev/null | while IFS= read -r _fdr_ln; do
            case "$_fdr_ln" in
                NEW\|*)  printf '%s\n' "${_fdr_ln#NEW|}" >> "$fdr_w/docs.new" ;;
                GONE\|*) printf '%s\n' "${_fdr_ln#GONE|}" >> "$fdr_w/docs.gone" ;;
            esac
        done
    else
        # 兜底：后台 docs.snap 尚未完成就极速退出，或旧版暂停只留了 docs.mark / docs.list。
        # 过滤掉 mtime > now + 60 的未来时间戳文件，防止 vfat 时区偏移把整库书误判为新书触发 doFullScan 1。
        _fdr_now=$(date +%s 2>/dev/null || echo 0)
        _fdr_lim=$(( ${_fdr_now:-0} + 60 ))
        _fdr_fmt=
        if stat -c '%Y' /dev/null >/dev/null 2>&1; then _fdr_fmt=gnu
        elif stat -f '%m' /dev/null >/dev/null 2>&1; then _fdr_fmt=bsd; fi
        ( cd "$_fdr_base" 2>/dev/null && find documents -type f -newer "$fdr_w/docs.mark" 2>/dev/null ) \
            | grep -v -e '\.sdr/' -e '/\.' -e '\.part$' -e '\.partial$' -e '\.tmp$' -e '\.tmp\.' -e '\.lck$' -e '\.lock$' -e '\.bak$' -e '\.journal$' -e '~$' \
            | while IFS= read -r fdr_f; do
                [ -n "$fdr_f" ] || continue
                if [ "$_fdr_now" -gt 0 ] 2>/dev/null && [ -n "$_fdr_fmt" ]; then
                    if [ "$_fdr_fmt" = gnu ]; then _fdr_mt=$(stat -c '%Y' "$_fdr_base/$fdr_f" 2>/dev/null)
                    else _fdr_mt=$(stat -f '%m' "$_fdr_base/$fdr_f" 2>/dev/null); fi
                    case "$_fdr_mt" in ''|*[!0-9]*) ;; *) [ "$_fdr_mt" -gt "$_fdr_lim" ] 2>/dev/null && continue ;; esac
                fi
                printf '%s\n' "$fdr_f" >> "$fdr_w/docs.new"
            done
        if [ -s "$fdr_w/docs.list" ]; then
            while IFS= read -r fdr_f; do
                [ -n "$fdr_f" ] || continue
                fw_is_crash_dump "${fdr_f##*/}" && continue
                case "$fdr_f" in *.part|*.partial|*.tmp|*.tmp.*|*.lck|*.lock|*.bak|*.journal|*~) continue ;; esac
                [ -e "$_fdr_base/$fdr_f" ] || printf '%s\n' "$fdr_f" >> "$fdr_w/docs.gone"
            done < "$fdr_w/docs.list"
            if [ ! -s "$fdr_w/docs.new" ] && [ -n "$2" ] && [ -n "$3" ] && [ "$2" != "$3" ]; then
                ( cd "$_fdr_base" 2>/dev/null && find documents -type f 2>/dev/null ) \
                    | grep -v -e '\.sdr/' -e '/\.' -e '\.part$' -e '\.partial$' -e '\.tmp$' -e '\.tmp\.' -e '\.lck$' -e '\.lock$' -e '\.bak$' -e '\.journal$' -e '~$' \
                    | awk 'NR==FNR { seen[$0]=1; next } !($0 in seen)' "$fdr_w/docs.list" - > "$fdr_w/docs.new" 2>/dev/null
            fi
        fi
    fi
    while IFS= read -r fdr_f; do
        [ -n "$fdr_f" ] || continue
        fw_is_crash_dump "${fdr_f##*/}" && { fdr_c=$((fdr_c + 1)); continue; }
        fdr_n=$((fdr_n + 1))
        [ "$fdr_n" -le 3 ] && fdr_sample="${fdr_sample:+$fdr_sample, }+$fdr_f"
    done < "$fdr_w/docs.new"
    while IFS= read -r fdr_f; do
        [ -n "$fdr_f" ] || continue
        fw_is_crash_dump "${fdr_f##*/}" && { fdr_c=$((fdr_c + 1)); continue; }
        fdr_gone_n=$((fdr_gone_n + 1))
        [ $((fdr_n + fdr_gone_n)) -le 3 ] && fdr_sample="${fdr_sample:+$fdr_sample, }-$fdr_f"
    done < "$fdr_w/docs.gone"
    fdr_total=$((fdr_n + fdr_gone_n))
    [ "$fdr_total" -gt 100 ] && fdr_full="$fdr_n changed, $fdr_gone_n removed"
    if [ -z "$fdr_full" ] && [ "$fdr_total" -gt 0 ]; then
        while IFS= read -r fdr_f; do
            [ -n "$fdr_f" ] || continue
            fw_is_crash_dump "${fdr_f##*/}" && continue
            _fw_tmo 4 lipc-set-prop com.lab126.scanner reScanFile "/mnt/us/$fdr_f" 2>/dev/null || true
        done < "$fdr_w/docs.new"
        while IFS= read -r fdr_f; do
            [ -n "$fdr_f" ] || continue
            fw_is_crash_dump "${fdr_f##*/}" && continue
            _fw_tmo 4 lipc-set-prop com.lab126.scanner reScanFile "/mnt/us/$fdr_f" 2>/dev/null || true
        done < "$fdr_w/docs.gone"
        t "fw: asked the Kindle indexer to reScanFile $fdr_n new/changed, $fdr_gone_n removed"   # 不写文件名：这份日志现在进诊断包
    fi
    if [ -n "$fdr_full" ]; then
        _fw_tmo 4 lipc-set-prop com.lab126.scanner doFullScan 1 2>/dev/null || true
        t "fw: full library rescan ($fdr_full)"
    fi
    fw_index_note "${fdr_n:-0}" "${fdr_gone_n:-0}" "${fdr_full:+1}"
    rm -f "$fdr_w/docs.mark" "$fdr_w/docs.list" "$fdr_w/docs.list.t" "$fdr_w/docs.snap" "$fdr_w/docs.snap.t" "$fdr_w/docs.snap.now" "$fdr_w/docs.new" "$fdr_w/docs.gone"
    _cw_n=$(fw_ccdb_count); [ -z "$_cw_n" ] || t "fw: library after returning: $_cw_n"
    return 0
}
# 每次回 Kindle 记一行 Kindle 索引的状态（#543 / #578 “回 Kindle 后一直重建索引”：现有诊断分不清是我们让它从头再来、
# Kindle 自己卡在某本书上、还是索引其实在正常推进）。只记数字，没有书名和文件名：书库条目数、索引目录的文件数和大小、
# 框架进程号和它用掉的 CPU 秒数（进程号变了 = 框架重启过）、这次我们请它重扫了几个文件、是不是整库重扫。
# 连着几行一比就能看出索引是在长、不动还是归零。记在用户存储上（系统盘回 Kindle 后可能已经卸掉），只留最近 120 行。
fw_index_note() {
    _in_f=${VD:-/mnt/base-us/veradroid-mini}/logs/index-history.log
    mkdir -p "${_in_f%/*}" 2>/dev/null || return 0
    _in_d="/mnt/us/system/Search Indexes"
    _in_kb=$(du -sk "$_in_d" 2>/dev/null | awk '{ print $1; exit }')
    _in_n=$(ls -A "$_in_d" 2>/dev/null | wc -l | tr -d ' ')
    _in_docs=$(ls /mnt/us/documents 2>/dev/null | wc -l | tr -d ' ')
    _in_p=$(pidof cvm 2>/dev/null | awk '{ print $1 }')
    _in_cpu=; [ -n "$_in_p" ] && _in_cpu=$(awk '{ printf "%d", ($14 + $15) / 100 }' /proc/$_in_p/stat 2>/dev/null)
    echo "$(date '+%F %T') mode=$(cat "$W/home.mode" 2>/dev/null || echo -) docs=${_in_docs:-?} idx_files=${_in_n:-?} idx_kb=${_in_kb:-?} cvm=${_in_p:--} cvm_cpu_s=${_in_cpu:--} rescan=+${1:-0}/-${2:-0} full=${3:-0}" >> "$_in_f" 2>/dev/null
    if [ "$(wc -l < "$_in_f" 2>/dev/null | tr -d ' ')" -gt 160 ] 2>/dev/null; then tail -n 120 "$_in_f" > "$_in_f.tmp" 2>/dev/null && mv -f "$_in_f.tmp" "$_in_f"; fi
    return 0
}
framework_stop() {
    mkdir -p $FWD $SYS || return 1
    pm_pending_guard
    # 每次启动 Android 重新计“看门狗拉起 vdkaf 的次数”（watchdog.sh，一次启动里最多 5 次，防它崩溃循环）。以前这个数放在内存盘里
    # 一直累加到 Kindle 重启：下面“界面已经暂停着”的这条路（更新后安装器直接启动我们）本身不起 vdkaf，每次都靠看门狗补，
    # 更新 5 次以后就再也没人起它——powerd 找不到 com.lab126.kaf，认为开机画面还开着，按电源键一律忽略（#568，PW3 0.9.189：
    # “更新后按电源键锁不了屏”；系统日志 “Splash screen is on. Ignoring power button”）。
    rm -f $W/vdkaf.restarts
    if framework_paused; then
        t "kindle ui already paused"
        # 停框架的方式下 vdkaf 要一直在：这条路上它多半已经被上一次的 stop.sh 停掉了，这里直接起，不等看门狗
        if fis "$FWD/mode" stop && type vdkaf_start >/dev/null 2>&1 && ! alive $W/vdkaf.pid; then
            vdkaf_start
        fi
        return 0
    fi
    type fw_home_settle >/dev/null 2>&1 && fw_home_settle
    fb_geom
    [ -n "$FB_STRIDE" ] && [ -n "$FB_ROWS" ] || { t "cannot read fb geometry"; return 1; }
    echo "$FB_STRIDE $FB_PANY $FB_ROWS $FB_ROT" > $FWD/geom
    dd if="${FB_DEV:-/dev/fb0}" of=$SYS/kindle-screen.raw bs=$FB_STRIDE skip=$FB_PANY count=$FB_ROWS 2>/dev/null
    # 启动途中画过提示（扩大存储空间……）：存下来的是我们的提示页，不是 Kindle 的画面，回去时不写回它
    # （12-29 PW5 模拟器：退出时又闪出“正在扩大存储空间”）
    rm -f $SYS/kindle-screen.stale
    [ -n "${OWN_PAGE:-}" ] && { : > $SYS/kindle-screen.stale; t "fw: the saved screen is our own notice: it will not be written back"; }
    OWN_PAGE=
    cat /proc/sys/kernel/core_pattern > $FWD/core_pattern
    # 从这里开始就有东西要恢复了：先立标记。以前标记在函数最后才写，中途被杀 / 出错时 framework_start 认为“没暂停”，
    # pillow、awesome、触摸都停着却没人恢复。
    : > $FWD/stopped; rm -f $FWD/stopdone; touch $FWD/paused
    stat -c %Y /mnt/base-us/documents > $W/docs.mtime 2>/dev/null      # 回到 Kindle 时用来判断书库目录有没有变过
    fw_ccdb_wait
    fw_night_off
    fw_docs_mark                                                          # 回来时只重扫变过的文件（fw_docs_rescan）
    echo "|/bin/true" > /proc/sys/kernel/core_pattern
    t "fw: screen saved"
    # 书库程序要停的时候（低内存模式、KINDLE_UI=stop）：先把它停掉，再关 pillow、冻 awesome / volumd（同 host/pw6）：它退出时要和这两个
    # 打交道，pillow 关着或 awesome 冻着会卡住、被当成挂死写转储。以前 legacy 在后台和别的服务一起停（pillow 已关、awesome 已冻）。
    fw_services
    fw_running > $FWD/running0          # 回来时用它找出“跟着框架一起停掉、却不会自己回来”的任务（要在先停书库之前记）
    case " $FW_SERVICES " in
        *" kppmainapp "*)
            if grep -qx kppmainapp $FWD/running0; then
                echo kppmainapp >> $FWD/stopped     # 马上记下：启动在这之后被叫停（stop.sh 结束 veradroid.sh）时也要把它起回来
                fw_stop_kpp
            fi ;;
    esac
    _fw_tmo 3 lipc-set-prop com.lab126.pillow disableEnablePillow disable 2>/dev/null || true
    killall -STOP awesome volumd 2>/dev/null
    fw_bar_freeze
    t "fw: pillow off, awesome stopped"
    _fw_tmo 3 env DISPLAY=:0 xinput disable kindle-input-pt 2>/dev/null || true
    t "fw: xinput off"
    # 屏幕已经存好了：先把开机画面画上去，后面停服务这几秒用户就不是对着书库发呆
    [ -n "$FRAMEWORK_AFTER_SAVE" ] && $FRAMEWORK_AFTER_SAVE
    # 各个服务并行停（以前一个一个停，要好几秒）
    # 停服务（每个要等它真的退出，一共要好几秒）放到后台做：Android 容器不依赖它们，可以同时开始启动。
    # 恢复（framework_start）会等 stopdone 出现再往下。
    # 中途叫停时 framework_start 写 $FWD/abort：后台这一段就不再起 vdkaf / 自检 / 冻进程（同 host/k49，KT5 早退出挂十几分钟）
    rm -f $FWD/stopdone $FWD/abort
    echo "$FW_MODE" > $FWD/mode
    (
        RUNNING=" $(tr '\n' ' ' < $FWD/running0) "
        for s in $FW_SERVICES; do
            case "$RUNNING" in *" $s "*) grep -qx $s $FWD/stopped || echo $s >> $FWD/stopped; ( stop $s >/dev/null 2>&1 ) & ;; esac
        done
        wait
        fw_clear_restart_counters
        if [ "$FW_MODE" = stop ] && [ ! -f $FWD/abort ]; then
            i=0; while pidof cvm >/dev/null 2>&1 && [ $i -lt 20 ] && [ ! -f $FWD/abort ]; do usleep 250000; i=$((i + 1)); done
            type fw_fm_reap >/dev/null 2>&1 && fw_fm_reap      # 停不干净的指标服务会让电源键等半分钟（kuihot.sh）
        fi
        if [ "$FW_MODE" = stop ] && [ ! -f $FWD/abort ]; then
            vdkaf_start
            # 自检：最多等 12 秒（vdkaf 自己会等框架把名字让出来）。答不上来（比如这个固件的 liblipc 不一样、进程起不来）
            # 就把框架起回去并记下来——宁可不省内存，也不能让电源键失灵。模式记成 stopfail：返回时照样要把跟着框架停掉的任务起回去。
            i=0; ok=
            while [ $i -lt 12 ]; do
                rd _vp "$W/vdkaf.pid"
                [ "$(_fw_tmo 3 lipc-get-prop com.lab126.kaf frameworkStarted 2>/dev/null)" = 1 ] && [ -n "$_vp" ] && kill -0 "$_vp" 2>/dev/null && { ok=1; break; }
                [ -f $FWD/abort ] && { ok=abort; break; }
                sleep 1; i=$((i + 1))
            done
            if [ -z "$ok" ]; then
                if [ -f "$W/direct-boot.active" ]; then
                    t "fw: vdkaf self-test timed out under direct-boot; skipping framework restart to avoid respawn loop"
                else
                    t "fw: vdkaf is not answering on com.lab126.kaf: starting the framework again, KINDLE_UI falls back to keep on this firmware"
                    vdkaf_stop; echo stopfail > $FWD/mode
                    vdkaf_id > $SYS/vdkaf.bad 2>/dev/null
                    rm -f /var/run/upstart/framework.restarts /var/local/upstart/framework.restarts 2>/dev/null
                    _fw_tmo 15 start framework >/dev/null 2>&1 || true
                fi
            fi
        fi
        [ "$FW_MODE" = freeze ] && [ ! -f $FWD/abort ] && fw_freeze
        if [ "$FW_MODE" = park ] && [ ! -f $FWD/abort ]; then
            FW_FREEZE_PROCS="KPPMainApp" fw_freeze
            kui_park_enter
        fi
        touch $FWD/stopdone
        # 挤压要等 zram（Android 开机时在暂停之后才开），不挡 stopdone：回 Kindle 时 framework_start 写 abort 叫它别再挤
        if [ "$FW_MODE" = park ] && [ ! -f $FWD/abort ]; then
            kui_park_squeeze
            type kui_park_again >/dev/null 2>&1 && kui_park_again      # 没压下去的等框架闲下来补压（kuihot.sh）
        fi
    ) &
    echo $! > $FWD/stopper
    case "$FW_MODE" in
        stop) t "kindle ui stopped (java framework + library app; services are being stopped in the background)" ;;
        freeze) t "kindle ui paused, background processes frozen (services are being stopped in the background)" ;;
        park) t "kindle ui paused and parked (framework kept, pages go to zram; services are being stopped in the background)" ;;
        *) t "kindle ui paused (services are being stopped in the background)" ;;
    esac
}

# 书库里的“VeraDroid 启动”入口。两种情况会让它不见：
#  1. 安装器刚写完入口文件就启动 Android，而启动时会停掉 Kindle 的 scanner（索引服务）——文件在，书库里却没有，
#     scanner 重新起来以后也不会自己补扫；
#  2. 用户在书库里把它删了（等于删了文件）。
# 回到 Kindle 界面、scanner 重新运行之后检查一次：文件没了就从程序目录补回来，书库数据库里没有就让 scanner 单独重扫这个文件。
# Kindle 给部分服务（stored 等）记“重启次数”：每启动一次加一，只有连续运行满 10 秒再停才清零；
# 累计超过 5 次，Kindle 就整机重启（/etc/upstart/mesquite_functions 的 respawn_script）。
# VeraDroid 每次进出都会停 / 起这些服务：回到 Kindle 不到 10 秒又进来（或者用“重启 Android”，停完马上起），
# 计数只增不减，第 6 次时 Kindle 会自己重启（2026-11-11 在 PW6 5.20.2 真机上发生，系统日志 "C stored:reboot"）。
# 这些停 / 起是我们主动做的，不是服务崩溃：每次停完、起之前把它们的计数清掉。
fw_clear_restart_counters() {
    # 本次开机内的重启次数在 /var/run/upstart/<服务>.restarts（超过 5 就重启整机），跨开机的重启计数在 /var/local/upstart/ 下同名文件
    # 我们主动停 / 起的每一个任务都清：固定那一批、这次实际停掉的、以及跟着框架停掉后由我们起回去的（$FWD/restored）
    for s in $FW_BASE statusbar kppmainapp framework $(cat $FWD/stopped $FWD/restored 2>/dev/null); do rm -f "/var/run/upstart/$s.restarts" "/var/local/upstart/$s.restarts" 2>/dev/null; done
}

# Kindle 自己的崩溃记录（*_crash_*.tgz / .txt / .mbp1，每份约 3.6 MB）会写进书库 documents：VeraDroid 停 / 恢复 Kindle 界面时
# 书库程序等系统进程偶尔被当成挂死（测试机 真机：从 11-13 到 11-15 攒了 40 份 KPPMainAppV2_*）。它们不是用户的书，却占空间、出现在书库里。
# 回到 Kindle 时挪到 veradroid/kindle-crash/（只留最近 6 份），连同索引服务给它们建的 .sdr 目录。
# 只认 Kindle 自己的命名：<进程>_<pid>_<版本>_crash_<月>_<日>_<时.分.秒>_<年>.<tgz|txt|mbp1>
# （例：KPPMainAppV2_25595_058-juno_1905_sangria_bellatrix4-479431_crash_Nov_15_19.22.27_2026.tgz）。
# 用户自己名字里带 “_crash_” 的书 / 笔记（my_crash_course.txt）绝不碰：挪走后这里只留 6 份，旧的会被删。
fw_is_crash_dump() { # basename
    echo "$1" | grep -qE '^[A-Za-z][A-Za-z0-9.-]*_[0-9]+_[^/]*_crash_[A-Z][a-z][a-z]_[0-9]{1,2}_[0-9]{2}\.[0-9]{2}\.[0-9]{2}_[0-9]{4}\.(tgz|txt|mbp1|sdr)$'
}
fw_tidy_crash() {
    _ftc_base=${FW_DOCS_BASE:-/mnt/base-us}
    D="$_ftc_base/documents"
    K=${FW_CRASH_DIR:-"$_ftc_base/veradroid-mini/kindle-crash"}
    _ftc_db=${FW_CC_DB:-/var/local/cc.db}
    n=0; _ftc_moved=
    for f in "$D"/*_crash_*.tgz "$D"/*_crash_*.txt "$D"/*_crash_*.mbp1; do
        [ -f "$f" ] || continue
        _ftc_bn=${f##*/}
        fw_is_crash_dump "$_ftc_bn" || continue
        mkdir -p "$K" 2>/dev/null || return 0
        if mv -f "$f" "$K/" 2>/dev/null; then
            n=$((n + 1))
            _ftc_moved="${_ftc_moved}${_ftc_moved:+
}$_ftc_bn"
        fi
        b=${f%.*}; [ -d "$b.sdr" ] && rm -rf "$b.sdr"
    done
    for s in "$D"/*_crash_*.sdr; do
        [ -d "$s" ] || continue; fw_is_crash_dump "${s##*/}" || continue; b=${s%.sdr}
        [ -e "$b.tgz" ] || [ -e "$b.txt" ] || [ -e "$b.mbp1" ] || rm -rf "$s"
    done
    [ -d "$K" ] && ls -t "$K" 2>/dev/null | tail -n +7 | while IFS= read -r x; do [ -n "$x" ] && rm -f "$K/$x"; done
    # #538：挪走 Kindle 崩溃转储后绝不再调 doFullScan 1（PW3 停/起 KPPMainApp 易产出崩溃文件，整库重扫极耗电）；
    # 改为仅对被挪走的单个路径调 reScanFile（若 cc.db 可查且根本没入库则连 reScanFile 都跳过），精确清除空条目。
    if [ "$n" -gt 0 ]; then
        _ftc_rs=0
        printf '%s\n' "$_ftc_moved" | while IFS= read -r _ftc_bn; do
            [ -n "$_ftc_bn" ] || continue
            _ftc_loc="/mnt/us/documents/$_ftc_bn"
            if command -v sqlite3 >/dev/null 2>&1 && [ -f "$_ftc_db" ]; then
                _ftc_cnt=$(sqlite3 "$_ftc_db" "select count(*) from Entries where p_location='$_ftc_loc'" 2>/dev/null)
                case "$_ftc_cnt" in 0) continue ;; esac
            fi
            _fw_tmo 4 lipc-set-prop com.lab126.scanner reScanFile "$_ftc_loc" 2>/dev/null || true
        done
        t "fw: moved $n Kindle crash file(s) out of documents to $K (per-file reScanFile, no full scan)"
    fi
    return 0
}

# 书架 / KUAL 的「排障」优先跑本地那份 VeraDroid-Mini-Repair.sh（用户以前手动放的，可能很旧）。
# 在线更新会带来 boot/repair/ 里的新版：本地已有的副本版本号（# VD_REPAIR_REV=）比它旧就换掉；不新建书架条目，只往 $VD/entries 补一份给 KUAL 用。
repair_entry_sync() {
    _rs="$VD/boot/repair/VeraDroid-Mini-Repair.sh"
    [ -f "$_rs" ] || return 0
    _rv=$(sed -n 's/^# VD_REPAIR_REV=\([0-9]\{1,12\}\).*/\1/p' "$_rs" 2>/dev/null | head -n 1)
    [ -n "$_rv" ] || return 0
    for _rd in "$VD/entries" /mnt/us/documents /mnt/base-us/documents; do
        _rf="$_rd/VeraDroid-Mini-Repair.sh"
        if [ ! -f "$_rf" ]; then
            [ "$_rd" = "$VD/entries" ] || continue
            mkdir -p "$_rd" 2>/dev/null || continue
        fi
        _lv=$(sed -n 's/^# VD_REPAIR_REV=\([0-9]\{1,12\}\).*/\1/p' "$_rf" 2>/dev/null | head -n 1)
        [ "${_lv:-0}" -ge "$_rv" ] 2>/dev/null && continue
        cp -f "$_rs" "$_rf.tmp.$$" 2>/dev/null && sh -n "$_rf.tmp.$$" 2>/dev/null && chmod 755 "$_rf.tmp.$$" 2>/dev/null \
            && mv -f "$_rf.tmp.$$" "$_rf" 2>/dev/null && t "repair: refreshed $_rf (rev ${_lv:-none} -> $_rv)"
        rm -f "$_rf.tmp.$$" 2>/dev/null
    done
    return 0
}

# 书库的“更新”入口（VeraDroid-Mini-Update.sh，#571）：缺了或和随启动包带来的不一样就补上，再让索引服务收进书库。
# 来源用 boot/entries/：老版本的在线更新只换 boot/，不认识新入口，放在 boot/ 里它们更新后也能铺出来
update_entry_ensure() {
    _us="$VD/boot/entries/VeraDroid-Mini-Update.sh"
    [ -f "$_us" ] || return 0
    for _ud in "$VD/entries" /mnt/base-us/documents /mnt/us/documents; do
        [ -d "$_ud" ] || continue
        _uf="$_ud/VeraDroid-Mini-Update.sh"
        cmp -s "$_us" "$_uf" 2>/dev/null && continue
        cp -f "$_us" "$_uf.tmp.$$" 2>/dev/null && chmod 755 "$_uf.tmp.$$" 2>/dev/null && mv -f "$_uf.tmp.$$" "$_uf" 2>/dev/null && t "launcher: Mini update entry placed at $_uf"
        rm -f "$_uf.tmp.$$" 2>/dev/null
    done
    _uf=/mnt/us/documents/VeraDroid-Mini-Update.sh
    [ -f "$_uf" ] && command -v sqlite3 >/dev/null 2>&1 && [ -f "${FW_CC_DB:-/var/local/cc.db}" ] || return 0
    # 只有明确查到 0 条才补扫（数据库被锁时返回空，同下面的 #538）
    [ "$(sqlite3 "${FW_CC_DB:-/var/local/cc.db}" "select count(*) from Entries where p_location='$_uf'" 2>/dev/null)" = 0 ] || return 0
    _fw_tmo 4 lipc-set-prop com.lab126.scanner reScanFile "$_uf" 2>/dev/null && t "launcher: asked the scanner to index the Mini update entry"
    return 0
}

# KUAL 插件跟着启动包更新：在线更新以前不带插件，装了 KUAL 的用户插件一直停在安装那天的版本
# （#411 排查时官网上的包也是旧的，后来的 su / 日志 / 完全退出 / 在线更新都送不到）。
# 两个插件：VeraDroid-Mini（启动 / 退出 / 更新 / 排障）和 veradroid-mini-manager（管理器，只能从官网单独下载，更没有别的更新途径）。
# 只在用户已经装了那个插件时才动（没装 KUAL 的不建目录）；按 rev 文件第一栏的数字比，启动包带的更新才换，
# 用户自己从官网下了更新的插件包时不会被换回旧的。逐个文件先写临时文件再改名；多出来的旧文件不删。
_kual_sync() { # 启动包里的插件目录 装着的插件目录
    _ks=$1; _kd=$2
    [ -f "$_ks/menu.json" ] && [ -f "$_ks/rev" ] && [ -f "$_kd/menu.json" ] || return 0
    _kn=$(sed -n '1s/^\([0-9]\{1,12\}\).*/\1/p' "$_ks/rev" 2>/dev/null)
    _ko=$(sed -n '1s/^\([0-9]\{1,12\}\).*/\1/p' "$_kd/rev" 2>/dev/null)
    [ -n "$_kn" ] && [ "$_kn" -gt "${_ko:-0}" ] 2>/dev/null || return 0
    for _kf in "$_ks"/*.sh "$_ks"/bin/*.sh; do
        [ -f "$_kf" ] || continue
        sh -n "$_kf" 2>/dev/null || { t "kual: $_kf does not parse, plugin left as it is"; return 0; }
    done
    _kok=1
    for _kf in "$_ks"/* "$_ks"/bin/*; do
        [ -f "$_kf" ] || continue
        _kb=${_kf#"$_ks"/}; [ "$_kb" = rev ] && continue
        case "$_kb" in */*) mkdir -p "$_kd/${_kb%/*}" 2>/dev/null ;; esac
        cmp -s "$_kf" "$_kd/$_kb" 2>/dev/null && continue
        cp -f "$_kf" "$_kd/$_kb.tmp.$$" 2>/dev/null && mv -f "$_kd/$_kb.tmp.$$" "$_kd/$_kb" 2>/dev/null || _kok=
        rm -f "$_kd/$_kb.tmp.$$" 2>/dev/null
    done
    chmod 755 "$_kd"/*.sh "$_kd"/bin/*.sh 2>/dev/null
    # rev 最后写：中途失败的话下次再来一遍
    [ -n "$_kok" ] && cp -f "$_ks/rev" "$_kd/rev.tmp.$$" 2>/dev/null && mv -f "$_kd/rev.tmp.$$" "$_kd/rev" 2>/dev/null \
        && t "kual: ${_kd##*/} plugin refreshed (rev ${_ko:-none} -> $_kn)"
    rm -f "$_kd/rev.tmp.$$" 2>/dev/null
    return 0
}
kual_plugin_ensure() {
    _ke=${FW_KUAL_EXT:-/mnt/us/extensions}
    _kual_sync "$VD/boot/kual/VeraDroid-Mini" "$_ke/VeraDroid-Mini"
    _kual_sync "$VD/boot/kual/veradroid-mini-manager" "$_ke/veradroid-mini-manager"
    return 0
}

# 两个版本都装着时（#723：一段时间只用其中一个，另一个的入口在书库里“不见了”，重启才回来）：回到 Kindle 时顺带看一眼完整版的入口。
# 文件在、索引里没有这一条就补扫；被 8 本以上更新的书挤到后面就提回来一次。只动时间和索引，不改它的内容；没装完整版就什么都不做。
launcher_sibling() {
    _ls_e=${LS_ENTRY:-/mnt/us/documents/VeraDroid.sh}; _ls_db=${LS_DB:-/var/local/cc.db}
    [ -d "${LS_PROG:-/mnt/base-us/veradroid/boot}" ] && [ -f "$_ls_e" ] && [ ! -L "$_ls_e" ] && [ -f "$_ls_db" ] || return 0
    grep -q '/mnt/base-us/veradroid/boot/veradroid.sh' "$_ls_e" 2>/dev/null || return 0      # 同名的安装器 / 用户自己的文件不碰
    command -v sqlite3 >/dev/null 2>&1 || return 0
    _ls_n=$(sqlite3 "$_ls_db" "select count(*) from Entries where p_location='$_ls_e'" 2>/dev/null)
    case "$_ls_n" in ''|*[!0-9]*) return 0 ;; esac                       # 数据库被锁着：查不到，下次再说
    if [ "$_ls_n" = 0 ]; then _fw_tmo 4 lipc-set-prop com.lab126.scanner reScanFile "$_ls_e" 2>/dev/null && t "launcher: the other edition's entry was missing from the library index, indexed it again"; return 0; fi
    _ls_n=$(sqlite3 "$_ls_db" "select count(*) from Entries where p_isVisibleInHome=1 and p_type like 'Entry:Item%' and p_type!='Entry:Item:Dictionary' and p_lastAccess>(select max(p_lastAccess) from Entries where p_location='$_ls_e')" 2>/dev/null)
    case "$_ls_n" in ''|*[!0-9]*) return 0 ;; esac
    [ "$_ls_n" -ge 8 ] || return 0
    touch "$_ls_e" 2>/dev/null
    _fw_tmo 4 lipc-set-prop com.lab126.scanner reScanFile "$_ls_e" 2>/dev/null && t "launcher: the other edition's entry was behind $_ls_n newer items in the library, brought it forward"
    return 0
}
launcher_ensure() {
    launcher_sibling
    repair_entry_sync 2>/dev/null || true
    update_entry_ensure 2>/dev/null || true
    kual_plugin_ensure 2>/dev/null || true
    # Guard both /mnt/base-us/documents (ext4) and /mnt/us/documents (FUSE) so returning from sleep never loses the library entry
    for _ldir in /mnt/base-us/documents /mnt/us/documents; do
        [ -d "$_ldir" ] || continue
        _lf="$_ldir/VeraDroid-Mini.sh"
        if [ ! -f "$_lf" ] && [ -f "$VD/entries/VeraDroid-Mini.sh" ]; then
            cp -f "$VD/entries/VeraDroid-Mini.sh" "$_lf.tmp.$$" 2>/dev/null && chmod 755 "$_lf.tmp.$$" 2>/dev/null && mv -f "$_lf.tmp.$$" "$_lf" 2>/dev/null && t "launcher: Mini library entry file restored at $_lf"
        fi
    done
    [ -d /mnt/us/documents ] || return 0
    L="/mnt/us/documents/VeraDroid-Mini.sh"
    if [ ! -f "$L" ]; then
        [ -f "$VD/entries/VeraDroid-Mini.sh" ] || return 0
        cp -f "$VD/entries/VeraDroid-Mini.sh" "$L" 2>/dev/null && chmod 755 "$L" 2>/dev/null && t "launcher: Mini library entry file restored" || return 0
    elif command -v sqlite3 >/dev/null 2>&1 && [ -f "${FW_CC_DB:-/var/local/cc.db}" ]; then
        _le_db=${FW_CC_DB:-/var/local/cc.db}
        n=$(sqlite3 "$_le_db" "select count(*) from Entries where p_location='$L'" 2>/dev/null)
        # #538：cc.db 被框架/scanner 锁住时 sqlite3 可能返回空；仅明确查到数字时继续，避免误当成“条目丢失”反复 reScanFile
        case "$n" in ''|*[!0-9]*) return 0 ;; esac
        if [ "$n" -gt 0 ] 2>/dev/null; then
            # 书库按“最近”排：Mini 启动入口要排在 Mini 卸载/排障入口前面（绝不触碰完整版 VeraDroid 入口）
            la=$(sqlite3 "$_le_db" "select max(p_lastAccess) from Entries where p_location='$L'" 2>/dev/null)
            lo=$(sqlite3 "$_le_db" "select max(p_lastAccess) from Entries where p_location like '/mnt/us/documents/VeraDroid-Mini-%.sh'" 2>/dev/null)
            if [ -n "$la" ] && [ -n "$lo" ] && [ "$la" -le "$lo" ] 2>/dev/null; then
                touch "$L" 2>/dev/null
                _fw_tmo 4 lipc-set-prop com.lab126.scanner reScanFile "$L" 2>/dev/null && t "launcher: Mini start entry was below other Mini entries in the library, indexed it again"
                return 0
            fi
            # 已经在书库里。封面：索引服务从脚本头的 "# Icon:" 解出 <文件>.sdr/icon.png；没有这张图时书库显示成普通文档的样子。
            # 每个固件版本只补扫一次（有的越狱环境不解图标，不要每次返回都重扫）。
            [ -f "$L.sdr/icon.png" ] && return 0
            fwv=$(head -1 /etc/prettyversion.txt 2>/dev/null)
            _li_f="$VD/launcher-icon.tried"
            [ "$(cat "$_li_f" 2>/dev/null)" = "$fwv" ] && return 0
            [ "$(cat "$SYS/launcher-icon.tried" 2>/dev/null)" = "$fwv" ] && { echo "$fwv" > "$_li_f" 2>/dev/null; return 0; }
            echo "$fwv" > "$_li_f" 2>/dev/null
            _fw_tmo 4 lipc-set-prop com.lab126.scanner reScanFile "$L" 2>/dev/null && t "launcher: entry has no cover image, asked the scanner to index it again"
            return 0
        fi
    else
        return 0
    fi
    _fw_tmo 4 lipc-set-prop com.lab126.scanner reScanFile "$L" 2>/dev/null && t "launcher: asked the scanner to index the library entry"
}

# Kindle 自己的 /etc/upstart/chroot.conf（浏览器用的 chroot）每次 framework_ready 都把 /lib、/proc、/dev、/usr/bin/chromium、
# /usr/lib 等重新绑到 /var/tmp/chroot 下面，可它的 chroot_umount 并不卸这几项：框架每重启一次就多叠一层。
# KINDLE_UI=stop（legacy 512 MB 机型的默认）每次回 Kindle 都重启框架：PW5 模拟器 9 次后每项叠了 10 层，测试机 上 75 层、/proc/mounts 570 行。
# 框架回来后把多出来的层去掉，只留一层。只动下面没有别的挂载的那几项（/usr/lib 上还压着 pango / locale 的绑定，层次关系
# 说不清，不碰）。
fw_chroot_dedupe() {
    i=0; _cd_t0=$(_fw_now_s)
    while [ $i -lt 25 ] && [ $(( $(_fw_now_s) - _cd_t0 )) -lt 5 ] && _fw_tmo 3 initctl status chroot 2>/dev/null | grep -q "start/"; do usleep 200000 2>/dev/null || sleep 1; i=$((i + 1)); done
    n=0
    for m in $(awk '$2 ~ "^/var/tmp/chroot/" {print $2}' /proc/mounts | sort | uniq -d); do
        awk -v d="$m/" 'index($2, d) == 1 { f = 1 } END { exit !f }' /proc/mounts && continue
        c=$(awk -v m="$m" '$2 == m' /proc/mounts | wc -l)
        while [ "$c" -gt 1 ]; do umount -l "$m" 2>/dev/null || break; c=$((c - 1)); n=$((n + 1)); done
    done
    [ $n -gt 0 ] && t "fw: dropped $n stacked binds under /var/tmp/chroot (chroot.conf re-binds them on every framework start)"
    return 0
}
# 框架冷启动完成：登录服务能回答（cvm 登记了 com.lab126.amazonRegistrationService），framework_setup 也做完了（它发出 framework_ready，
# upstart 随后起书库程序等一批任务）。
# #529：真实经过秒数严格封顶 FW_READY_MAX（默认 90 秒），所有 lipc/initctl 均加超时保护；
# 超过 FW_READY_FALLBACK_S（默认 25 秒）后若未注册/老固件 amazonRegistrationService 无应答，但 frameworkStarted=1 且书库已就绪，提前放行，不再傻等 3 分钟。
fw_wait_ready() {
    FW_READY_OK=0
    _wr_t0=$(_fw_now_s); max=${FW_READY_MAX:-90}; _wr_fb=${FW_READY_FALLBACK_S:-25}
    while :; do
        _wr_el=$(( $(_fw_now_s) - _wr_t0 ))
        if _fw_tmo 3 lipc-get-prop com.lab126.amazonRegistrationService isRegistered >/dev/null 2>&1 && ! _fw_tmo 3 initctl status framework_setup 2>/dev/null | grep -q "start/"; then
            if [ -f /etc/upstart/kppmainapp.conf ]; then
                j=0; while [ $j -lt 10 ] && ! _fw_tmo 3 initctl status kppmainapp 2>/dev/null | grep -q "start/"; do usleep 200000 2>/dev/null || sleep 1; j=$((j + 1)); done
            fi
            FW_READY_OK=1
            t "fw: framework ready after ${_wr_el}s (registration service answers: $(_fw_tmo 3 lipc-get-prop com.lab126.amazonRegistrationService isRegistered 2>/dev/null))"
            return 0
        fi
        if [ $_wr_el -ge $_wr_fb ] && [ "$(_fw_tmo 3 lipc-get-prop com.lab126.kaf frameworkStarted 2>/dev/null)" = 1 ] && ! _fw_tmo 3 initctl status framework_setup 2>/dev/null | grep -q "start/"; then
            if [ ! -f /etc/upstart/kppmainapp.conf ] || _fw_tmo 3 lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw go; then
                FW_READY_OK=1
                t "fw: framework ready after ${_wr_el}s (fallback: frameworkStarted=1)"
                return 0
            fi
        fi
        [ $_wr_el -ge $max ] && break
        sleep 1
    done
    t "fw: framework not ready after ${max}s (elapsed $(( $(_fw_now_s) - _wr_t0 ))s)"
    return 1
}

# 回 Kindle 时框架冷启动超过 105 秒，Kindle 的 framework_setup 就当它卡死：用 gdb 抓现场（越狱打开了它的调试开关，于是弹“正在收集
# 调试信息”、往用户盘写约 120 MB 的 cvm_*.core、书库里多出两本 cvm_*_crash_*），再把快起好的框架整个重启一遍（#776 #785，Voyage
# 模拟器复现）。框架其实只是慢。它的计时就是一个 lipc-wait-event 进程：等到 FW_SLOW_S（75）秒还没起来就暂停这个进程，框架一答
# “已启动”就放开。它醒来就算已经超时，framework_setup 也会再问一次状态，看到已启动就照常往下走。最多替它多等到 FW_SLOW_MAX
# （290）秒，之后放开，照 Kindle 原来的办法处理。FW_SLOW_S=0 关掉。
fw_slow_guard() {
    [ "${FW_SLOW_S:-75}" != 0 ] || return 0
    (
        cd /; _sg_p=${VD_PROCFS:-/proc}; _sg_t0=; _sg_w=; _sg_n=0
        trap '[ -n "$_sg_w" ] && kill -CONT $_sg_w; exit 0' TERM INT HUP
        while [ $_sg_n -lt 200 ]; do
            _sg_now=$(cut -d. -f1 $_sg_p/uptime); _sg_f=
            for _sg_q in $(pidof lipc-wait-event); do
                case "$(tr '\0' ' ' < $_sg_p/$_sg_q/cmdline)" in *"com.lab126.kaf FrameworkStarted "*) _sg_f=$_sg_q; break ;; esac
            done
            if [ -n "$_sg_f" ]; then
                [ -n "$_sg_t0" ] || _sg_t0=$_sg_now
                if [ -z "$_sg_w" ] && [ $((_sg_now - _sg_t0)) -ge "${FW_SLOW_S:-75}" ]; then
                    kill -STOP $_sg_f && _sg_w=$_sg_f
                    echo "[$(date '+%H:%M:%S')] fw: kindle framework still loading after $((_sg_now - _sg_t0))s: holding the Kindle's 105 s start timeout" >> "${LOG:-/dev/null}"
                fi
            elif [ -n "$_sg_t0" ]; then _sg_w=; break; fi        # 它自己等到了，或者框架被叫停
            if [ -n "$_sg_w" ]; then
                _sg_r=$(lipc-get-prop com.lab126.kaf frameworkStarted)
                if [ "$_sg_r" = 1 ] || [ $((_sg_now - _sg_t0)) -ge "${FW_SLOW_MAX:-290}" ]; then
                    kill -CONT $_sg_w
                    echo "[$(date '+%H:%M:%S')] fw: start timeout released after $((_sg_now - _sg_t0))s (frameworkStarted=$_sg_r)" >> "${LOG:-/dev/null}"
                    _sg_w=; break
                fi
            fi
            sleep 2; _sg_n=$((_sg_n + 1))
        done
        [ -n "$_sg_w" ] && kill -CONT $_sg_w
    ) </dev/null >/dev/null 2>&1 3>&- &
}
framework_start() {
    pm_pending_guard
    framework_paused || { t "kindle ui not paused"; return 0; }
    FW_T0=$(_fw_now_s)
    # 后台停服务还没做完：叫它别再往下做，等它收尾；最多 20 秒，过了就把那一段杀掉再往下（同 host/k49）
    if [ ! -f $FWD/stopdone ] && [ -f $FWD/stopper ]; then
        touch $FWD/abort
        _st_t0=$(_fw_now_s); i=0
        while [ ! -f $FWD/stopdone ] && [ $i -lt 100 ] && [ $(( $(_fw_now_s) - _st_t0 )) -lt 20 ]; do
            usleep 200000 2>/dev/null || sleep 1; i=$((i + 1))
        done
        if [ -f $FWD/stopdone ]; then t "fw: early return: background service stop wound up after $(( $(_fw_now_s) - _st_t0 ))s" >> $LOG 2>/dev/null
        else
            sp=$(cat $FWD/stopper 2>/dev/null); [ -n "$sp" ] && kill "$sp" 2>/dev/null
            t "fw: early return: background service stop still busy after 20 s: ended it" >> $LOG 2>/dev/null
        fi
    fi
    # park：叫还在等 zram 的挤压别做了，组拆掉（框架、书库程序的页用到时自己从 zram 换回来）
    touch $FWD/abort 2>/dev/null
    kui_unpark
    fw_fb_restore
    _fw_tmo 3 env DISPLAY=:0 xinput enable kindle-input-pt 2>/dev/null || true
    fw_bar_thaw
    killall -CONT awesome 2>/dev/null
    if [ -f "$SYS/kindle-screen.stale" ]; then
        rm -f "$SYS/kindle-screen.stale"
        command -v xrefresh >/dev/null 2>&1 && { _fw_tmo 3 env DISPLAY=:0 xrefresh 2>/dev/null || true; }
        t "fw: saved screen was our own notice: screen cleared and the Kindle UI asked to redraw everything"
    fi
    # USB（固件 5.16.3 以后是 MTP：volumd 收到插线事件后用 lipc 叫 com.lab126.mtp 的 startMtp，由它打开 USB 设备）。
    # 以前是先唤醒 volumd、一秒多以后才把停掉的 mtp 起回来：volumd 一醒就处理停着期间攒下的插线事件，这时 MTP 服务还没登记。
    # 用户报告（KT6 5.17）退出后 USB 连电脑只有一个打不开的盘、重启才好；模拟器没有 USB 主机也没有 mtp 任务，这个顺序是不是
    # 那次故障的原因没法在模拟器上证实，但顺序本身是错的：先把 mtp 起回来、等它登记好，再唤醒 volumd。
    if grep -qx mtp $FWD/stopped 2>/dev/null; then
        rm -f /var/run/upstart/mtp.restarts /var/local/upstart/mtp.restarts 2>/dev/null
        _fw_tmo 10 start mtp >/dev/null 2>&1 || true
        # 登记好了没有：lipc-get-prop 返回 3（lipcErrNoSuchSource）= 这个名字还没人登记；别的返回值（包括“没有这个属性”）都说明服务在了
        i=0; _mt_t0=$(_fw_now_s)
        while [ $i -lt 15 ] && [ $(( $(_fw_now_s) - _mt_t0 )) -lt 5 ]; do
            _fw_tmo 2 lipc-get-prop com.lab126.mtp isMtpStarted >/dev/null 2>&1; _mrc=$?
            [ "$_mrc" = 3 ] || break
            usleep 200000 2>/dev/null || sleep 1; i=$((i + 1))
        done
        t "fw: mtp back before volumd (waited $(( $(_fw_now_s) - _mt_t0 ))s)"
    fi
    # 为 USB 大容量存储停 Android（usb_hold_volumd）：系统盘卸完以前不唤醒 volumd，stop.sh 结尾再放开
    if usb_hold_active; then t "fw: volumd kept stopped until the system image is released (usb mass storage)"
    else killall -CONT volumd 2>/dev/null; fi
    _fw_tmo 3 lipc-set-prop com.lab126.pillow disableEnablePillow enable 2>/dev/null || true
    # Restart scanner/stored before asking the home app to draw. If KPP_HOME is
    # opened first, its cached book list can be shown and KUAL/KOReader launcher
    # entries look missing until the next reboot.
    fw_clear_restart_counters
    NOFW=; rd _rdc "$FWD/mode"; case "$_rdc" in stop|stopfail) NOFW=1 ;; esac
    _fw_lib_frozen=; grep -q '^KPPMainApp ' $FWD/frozen 2>/dev/null && _fw_lib_frozen=1     # 书库程序是冻着的（freeze 方式）
    fw_home_mark0
    fw_unfreeze
    [ -n "$_fw_lib_frozen" ] && fw_lib_boost
    t "fw: screen, input, pillow and library app back ($(( $(_fw_now_s) - FW_T0 ))s)"
    # 书库程序（kppmainapp）不能比框架先起来（同 host/k49）：框架停过时由 upstart 在 framework_ready 之后自己起它，
    # 等登录服务能回答后再检查，超时没起来才自己补起，避免掉登录显示“欢迎使用 Kindle”。
    fw_svc=
    for s in $(cat $FWD/stopped 2>/dev/null); do
        case "$s" in framework) continue ;; kppmainapp) [ -n "$NOFW" ] && continue ;; esac
        fw_svc="$fw_svc $s"
    done
    if [ -n "$NOFW" ]; then
        vdkaf_stop
        killall vdkaf vdkaf-sf 2>/dev/null      # 被叫停的后台那一段刚起、漏记 pid 的也不能留（它顶着 com.lab126.kaf）
        if pidof vdkaf vdkaf-sf >/dev/null 2>&1; then
            usleep 300000 2>/dev/null || sleep 1
            killall -9 vdkaf vdkaf-sf 2>/dev/null
        fi
        fw_slow_guard        # 框架起得慢时，别让 Kindle 当它卡死重来一遍
        # 框架先起（别的任务有些要等它），再起其余的。每个 start 加 15 秒超时，避免卡死拖垮整条退出链路
        ( grep -qx framework $FWD/stopped 2>/dev/null && _fw_tmo 15 start framework >/dev/null 2>&1
          for s in $fw_svc; do _fw_tmo 15 start "$s" >/dev/null 2>&1; done ) & fw_svp=$!
        # 框架要重新启动（冷启动约一分钟，老机型几分钟）：先告诉用户在等什么，不然屏幕上是停之前存下的那一帧，点了没反应
        fw_wait_screen || splash "正在恢复 Kindle 界面，请稍候…" 36
        # 一步步等 Kindle 自己起来（fw_cold_wait）。以前是先 fw_wait_ready（最多 3 分钟）、再等起服务的后台 30 秒、
        # 再把跟着框架停掉的任务一个个起回去（每个最多 15 秒）、再去掉 chroot 叠的挂载（最多 10 秒），最后才叫书库回主页：
        # 那几样都不影响主页，挪到主页出来之后做
        fw_cold_wait || true
        FW_HOME_MAX=5
    else
        # 审计 r108 #6：upstart 的 start 在任务 pre-start 卡住时不返回，“返回 Kindle”不能无限等：每个最多 15 秒
        # perf/kui-freeze：以前十来个服务一个个等着起（PW5 模拟器 park 返回时这一段十几秒，书库早就能点了）。
        # 书库回主页之前只等 stored / scanner（见上：先开 KPP_HOME 会显示缓存的书单），其余的放后台一起起
        fw_bg=
        for s in $fw_svc; do
            case "$s" in stored|scanner) _fw_tmo 15 start "$s" >/dev/null 2>&1 ;; *) fw_bg="$fw_bg $s" ;; esac
        done
        # 书库程序刚解冻时（见 fw_lib_boost）：其余服务晚几秒再起，别和它抢 CPU
        _fw_bgd=0; [ -n "$_fw_lib_frozen" ] && _fw_bgd=${FW_BG_DELAY:-8}
        [ -n "$fw_bg" ] && ( cd / && { [ "$_fw_bgd" = 0 ] || sleep $_fw_bgd; }; for s in $fw_bg; do ( _fw_tmo 15 start "$s" >/dev/null 2>&1 ) & done; wait ) </dev/null >/dev/null 2>&1 &
        t "fw: stored / scanner back ($(( $(_fw_now_s) - FW_T0 ))s), starting${fw_bg:- nothing else} in the background$([ "$_fw_bgd" = 0 ] || echo " after ${_fw_bgd}s")"
    fi
    [ -n "$NOFW" ] || sleep 1
    kindle_home
    FW_DRAW=; FW_HOME_MAX=
    type vp_ticker_stop >/dev/null 2>&1 && vp_ticker_stop
    if [ -n "$NOFW" ]; then
        # 主页已经叫出来了：这些是 Kindle 后台的事，不影响用户用书库
        _svp_t0=$(_fw_now_s); i=0
        while kill -0 $fw_svp 2>/dev/null && [ $i -lt 50 ]; do
            [ $(( $(_fw_now_s) - _svp_t0 )) -ge 10 ] && break
            usleep 200000 2>/dev/null || sleep 1; i=$((i + 1))
        done
        if kill -0 $fw_svp 2>/dev/null; then
            t "fw: framework / services still starting after 10s wait: terminating leftover starter ($fw_svp)"
            kill "$fw_svp" 2>/dev/null
        fi
        if grep -qx kppmainapp $FWD/stopped 2>/dev/null && ! _fw_tmo 3 initctl status kppmainapp 2>/dev/null | grep -q "start/"; then
            t "fw: library app still not started: starting it"
            _fw_tmo 15 start kppmainapp >/dev/null 2>&1 || true
        fi
        if [ "${FW_READY_OK:-1}" = 0 ]; then
            t "fw: framework wait timed out, restoring dependent services in background"
            ( cd / && fw_restore_running ) </dev/null >/dev/null 2>&1 &
        else
            fw_restore_running
        fi
        fw_chroot_dedupe
        fw_rlog "kindle ui resumed ($(( $(_fw_now_s) - ${FW_T0:-$(_fw_now_s)} ))s since the return began)"
    fi
    [ -f $FWD/core_pattern ] && cat $FWD/core_pattern > /proc/sys/kernel/core_pattern
    fw_night_restore
    rm -rf $FWD
    # Android 运行期间 Kindle 的索引服务是停的：这期间传进 documents 的书，回来以后要让它整库重扫一次才会出现在书库里
    dm0=$(cat $W/docs.mtime 2>/dev/null); dm1=$(stat -c %Y /mnt/base-us/documents 2>/dev/null); rm -f $W/docs.mtime
    # 框架冷启动（stop 模式）约一分钟后 framework_ready 才触发 chroot.conf：脱离 stop.sh 进程与文件描述符后再延迟去重，防止 2 分钟内插 USB 报 EBUSY
    if [ -n "$NOFW" ]; then
        ( cd / && setsid sh -c 'sleep 120; i=0; while [ $i -lt 50 ] && initctl status chroot 2>/dev/null | grep -q "start/"; do usleep 200000; i=$((i + 1)); done; for m in $(awk "\$2 ~ \"^/var/tmp/chroot/\" {print \$2}" /proc/mounts | sort | uniq -d); do awk -v d="$m/" "index(\$2, d) == 1 { f = 1 } END { exit !f }" /proc/mounts && continue; c=$(awk -v m="$m" "\$2 == m" /proc/mounts | wc -l); while [ "$c" -gt 1 ]; do umount -l "$m" 2>/dev/null || break; c=$((c - 1)); done; done' </dev/null >/dev/null 2>&1 & )
    fi
    # Synchronously ensure VeraDroid-Mini.sh exists on user store before handing back to Kindle UI
    launcher_ensure 2>/dev/null || true
    if [ -f $W/usb.switched ]; then
        rm -f $W/usb.switched
        t "fw: usb switch active, skipping delayed post-resume tasks"
    else
        ( cd / && setsid sh -c 'sleep 10; [ -f "$1/usb.switched" ] && exit 0; [ -f "$1/fw/paused" ] && exit 0; [ -d /mnt/base-us/documents ] || exit 0; W=$1; VD=$2; SYS=$3; dm0=$4; dm1=$5; t() { echo "[$(date +%H:%M:%S)] $*" >> "$W/fw-after.log" 2>/dev/null; }; [ -f "$VD/boot/lib/framework.sh" ] && . "$VD/boot/lib/framework.sh" && { type fw_return_check >/dev/null 2>&1 && fw_return_check; type fw_home_check >/dev/null 2>&1 && { fw_home_check & }; type fw_scanner_wait >/dev/null 2>&1 && fw_scanner_wait 90; launcher_ensure; fw_tidy_crash; }; type fw_docs_rescan >/dev/null 2>&1 && fw_docs_rescan "$W" "$dm0" "$dm1"' _ "$W" "$VD" "$SYS" "$dm0" "$dm1" </dev/null >/dev/null 2>&1 & )
    fi
    t "kindle ui resumed"
}
