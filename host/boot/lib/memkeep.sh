# SPDX-License-Identifier: GPL-3.0-or-later
# 后台应用 / 内存管理（参考文石 Boox 的做法）。host/pw6、host/k49、host/legacy 三份完全相同（tests/memkeep-test.sh 核对）。
#
# 1. lmkd 杀进程的门槛（LMK_MINFREE）
#    Android 7.1 的 lmkd（Kindle 5.x 内核没有内核 LMK，lmkd 用 memcg 压力事件）：空闲内存和文件缓存都低于某一档就杀
#    oom_adj 不小于那一档的进程。ActivityManager 按“内存 + 屏幕尺寸”选表，Kindle 的大屏选了大屏手机那一档：
#    文件缓存 < 126 MB 就杀 adj >= 300、< 144 MB 杀缓存的应用。1 GB 的 PW6（测试机，2026-11-18）上打开豆瓣阅读 / 晋江，
#    多看、微信读书、豆瓣自己都被杀（桌面 adj 100、输入法 adj 200 也只差一档）。有了 zram，文件缓存常年在 120–150 MB，
#    这张表等于“一打开大应用就清后台”。
#    512 MB（2026-11-21 改）：前台 / 可见 / 可感知仍是 8 / 12 / 16 MB，备份 32 MB、缓存的应用 56 / 64 MB（以前 20 / 24 / 32 MB）。
#    PW5 用户诊断：番茄 + 它的编译把交换区占满、zram 分配失败，内核一直在换页（49 次 page allocation failure），
#    可文件页（应用的代码，正在被反复读回来）一直在 32 MB 以上，按旧表一个后台进程也不杀，机器卡死到只能强制重启。
#    auto：< 700 MB 用小内存表；1 GB 用 24/32/40/48/80/96 MB（前台 / 可见（桌面）/ 可感知（输入法）/
#    备份 / 缓存）。测试机 实测同样三个大应用：lmkd 一次都没杀，多看回去 0.9 s（以前冷启动 2.1 s）。
#    stock = 不改（原厂表）；也可以直接写 "页数:adj ..."（最多 6 对，1 页 = 4 KB）。
# 2. 第二块 zram（zram_extra）：zram0 已经在用（Kindle 自己开的，或者上次运行留下的，只能空着时改大小）而且比 ZRAM_MB 小，
#    用 hot_add 再加一块补上差额，不用 swapoff。只在 >= 700 MB 的机型上做（512 MB 机型有 zram_grow，压缩数据也占内存）。
# 3. 桌面 / 输入法不换出（MEM_KEEP）：放进单独的 memory cgroup（vdkeep，swappiness 0），回桌面、弹键盘时不用从 zram
#    解压页面。只针对这两个（加上 MEM_KEEP_APPS），总共几十 MB。auto = >= 700 MB 的机型开。
# 4. 后台应用定时停止（BG_STOP_MIN / BG_STOP_APPS，文石“应用冻结”的简化版）：列出来的应用离开前台超过 N 分钟就
#    am force-stop（文石是 5 分钟 + 停用包，这里不停用包）。默认关（BG_STOP_MIN=0）；BG_STOP_APPS 逗号分隔的包名。
#    桌面 / 输入法 / 当前前台的应用永远不停。
#    每个应用也可以在桌面的“应用优化”页单独设（宿主在 $X/appknobs 声明选项，存进 settings.apps / 合并表 $X/appprof）：
#    KEEPALIVE=1 保持后台（也放进 vdkeep，不被定时停止）；BGSTOP=N 离开前台 N 分钟后停止（0 = 不停）。
# 5. 开机自启（BOOT_BLOCK，文石 bootCompletedBlackSet）：第三方应用的开机广播接收器（BOOT_COMPLETED / LOCKED_BOOT_COMPLETED）
#    pm disable 掉，开机时不再自己起来、弹到桌面上面（稻壳阅读器的协议页盖住桌面，docs/TASKS.md）。闹钟 / 日历 / 待办类和
#    BOOT_ALLOW 里的包不动。关掉的记在 $SYS/bootblock.list，BOOT_BLOCK=0 时 pm enable 回来（本来就关着的不碰、不记）。默认开。
# 6. Wi-Fi 空闲关闭（WIFI_IDLE_OFF_MIN，文石 close_wifi_delay）：Android 在前台、Wi-Fi 收发低于 WIFI_IDLE_BPS 超过 N 分钟就关
#    Wi-Fi；之后前台一换应用 / 回桌面就重新打开。默认关（推送 / 同步会断）。
# 前台信号来自 appprof_fg（VeraHome 的 "fg <包名>"），这里只记时间：mem_fg。

# 读小文件不起进程（看门狗一轮里七成的外部命令是 $(cat 小文件)，走查 12-25）。每个用到的文件自己带一份定义：有的库会被单独引用。
# fis <文件> <值>：文件第一行等于这个值（代替 [ "$(cat f 2>/dev/null)" = v ]）；rd <变量> <文件>：第一行读进变量，读不了时变量为空并返回 1。
fis() { _fi=; [ -r "$1" ] && { read -r _fi < "$1"; } 2>/dev/null; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] || return 1; { read -r "$1" < "$2"; } 2>/dev/null; return 0; }
lmk_targets() {
    case "${LMK_MINFREE:-auto}" in
        stock|off|0) return 1 ;;
        auto)
            if lowmem_ram 2>/dev/null; then echo "2048:0 3072:100 4096:200 8192:300 14336:900 16384:906"
            else echo "6144:0 8192:100 10240:200 12288:300 20480:900 24576:906"; fi ;;
        *)
            lt_n=0
            for lt_p in $LMK_MINFREE; do
                case "$lt_p" in *[!0-9:-]*|:*|*:|*:*:*|*-*-*) return 1 ;; *:*) ;; *) return 1 ;; esac
                lt_n=$((lt_n + 1))
            done
            [ $lt_n -ge 1 ] && [ $lt_n -le 6 ] || return 1
            echo "$LMK_MINFREE" ;;
    esac
}

# 把门槛发给 lmkd（afterboot 的 lmk_tune 和 watchdog 在 system_server 重启后调用）
lmk_send() {
    lt_t=$(lmk_targets) || { t "lmk: lmkd thresholds left as stock (LMK_MINFREE=${LMK_MINFREE})"; return 0; }
    [ -x "$VD/bin/vdlmk" ] || { t "lmk: vdlmk missing"; return 0; }
    lt_s=/proc/$P/root/dev/socket/lmkd
    lt_i=0; while [ ! -S "$lt_s" ] && [ $lt_i -lt 30 ]; do sleep 1; lt_i=$((lt_i + 1)); done
    if [ -S "$lt_s" ]; then
        # lmkd 正在重启 / 刚换连接时偶尔连不上：隔 2 / 4 秒再试（GitHub #28）。LMK_QUIET=1（看门狗的定时补发）只在失败时记日志
        lt_ok=
        for lt_w in 2 4 0; do
            if [ -n "${LMK_QUIET:-}" ]; then "$VD/bin/vdlmk" "$lt_s" $lt_t >/dev/null 2>&1; else "$VD/bin/vdlmk" "$lt_s" $lt_t >>$LOG 2>&1; fi && { lt_ok=1; break; }
            [ $lt_w = 0 ] || sleep $lt_w
        done
        if [ -n "$lt_ok" ]; then [ -n "${LMK_QUIET:-}" ] || t "lmk: lmkd thresholds set ($lt_t)"; else t "lmk: vdlmk failed (3 tries)"; fi
    else
        t "lmk: lmkd socket missing, kernel minfree only"
    fi
}

# 第二块 zram：补到 ZRAM_MB（见上面 2.）
zram_extra() {
    case "${ZRAM_EXTRA:-auto}" in 0|off) return 0 ;; auto) lowmem_ram 2>/dev/null && return 0 ;; esac
    [ "${ZRAM_MB:-0}" -gt 0 ] 2>/dev/null || return 0
    [ -w /sys/class/zram-control/hot_add ] || return 0
    grep -q '^/dev/zram0 ' /proc/swaps || return 0
    # 已经有别的 zram 交换区（上次运行加的，Kindle 重启前一直在）：不再加
    awk '$1 ~ /^\/dev\/zram[1-9][0-9]*$/ { f = 1 } END { exit !f }' /proc/swaps && return 0
    ze_have=$(awk '$1 == "/dev/zram0" { print int($3 / 1024) }' /proc/swaps)
    ze_need=$((ZRAM_MB - ${ze_have:-0}))
    [ "$ze_need" -ge 64 ] || return 0
    ze_n=$(cat /sys/class/zram-control/hot_add 2>/dev/null)
    case "$ze_n" in ''|*[!0-9]*) t "zram: hot_add failed"; return 0 ;; esac
    ze_b=/sys/block/zram$ze_n
    ze_d=$(cat $ze_b/dev 2>/dev/null)
    [ -e /dev/zram$ze_n ] || { [ -n "$ze_d" ] && mknod /dev/zram$ze_n b ${ze_d%%:*} ${ze_d##*:} 2>/dev/null; }
    type zram_algo_lz4 >/dev/null 2>&1 && zram_algo_lz4 "$ze_b"
    if echo ${ze_need}M > $ze_b/disksize && mkswap /dev/zram$ze_n >/dev/null 2>&1 && swapon -p 100 /dev/zram$ze_n 2>/dev/null; then
        t "zram: zram0 busy at ${ze_have}MB, added zram$ze_n ${ze_need}MB (total ${ZRAM_MB}MB)"
    else
        echo 1 > $ze_b/reset 2>/dev/null; echo $ze_n > /sys/class/zram-control/hot_remove 2>/dev/null
        t "zram: could not add zram$ze_n"
    fi
    return 0
}

MEMKEEP_CG=/sys/fs/cgroup/memory/vdkeep
mem_keep_on() {
    case "${MEM_KEEP:-auto}" in 0|off) return 1 ;; auto) lowmem_ram 2>/dev/null && return 1 ;; esac
    return 0
}
# 桌面 / 输入法放进 vdkeep（进程号变了才写；进程没了 cgroup 自己就空了）。watchdog 每 20 秒、回桌面时各一次
mem_keep_tick() {
    mem_keep_on || return 0
    mk_r=${MEMKEEP_CG%/*}
    [ -f $mk_r/memory.swappiness ] || return 0
    if [ ! -d $MEMKEEP_CG ]; then
        mkdir $MEMKEEP_CG 2>/dev/null || return 0
        echo 0 > $MEMKEEP_CG/memory.swappiness 2>/dev/null
        echo 1 > $MEMKEEP_CG/memory.move_charge_at_immigrate 2>/dev/null
        t "memkeep: cgroup vdkeep (swappiness 0) for home / ime${MEM_KEEP_APPS:+ / $MEM_KEEP_APPS}"
    fi
    for mk_p in com.veradroid.mini com.veradroid.ime $(echo "$MEM_KEEP_APPS" | tr ',' ' ') $(mem_knob_pkgs KEEPALIVE 1); do
        for mk_id in $(pidof "$mk_p" 2>/dev/null); do
            grep -qx "$mk_id" $MEMKEEP_CG/cgroup.procs 2>/dev/null || echo "$mk_id" > $MEMKEEP_CG/cgroup.procs 2>/dev/null
        done
    done
    return 0
}
# 停止时：先解冻所有被冻结的后台应用，恢复可能残留的 wake_boost，再删掉 cgroup（Android 的进程都已经退出，空的才删得掉）
mem_keep_off() {
    bg_thaw_all
    wake_boost_heal force 2>/dev/null || true
    [ -d "$MEMKEEP_CG" ] && rmdir "$MEMKEEP_CG" 2>/dev/null
    [ -d "$MEMFG_CG" ] && rmdir "$MEMFG_CG" 2>/dev/null
    [ -d "$MEMSQ_CG" ] && { mem_squeeze_open; rmdir "$MEMSQ_CG" "$MEMSF_CG" 2>/dev/null; }
    return 0
}

MEMFG_CG=${MEMFG_CG:-/sys/fs/cgroup/memory/vdfg}
# 512MB 等内存紧张机型的前台阅读应用防换出保护（移植自完整版第十二棒 #521/#483，加固 #539/#540）：
# 只把当前前台第三方阅读应用临时放进 vdfg（swappiness=10，降低阅读翻页与唤醒期 kswapd0 换页风暴风险，
# 同时保留极端内存压力下的回收能力不致 OOM）；已在 vdkeep（swappiness=0）里的进程保持不动；切回桌面或切换应用时迁回根 cgroup。
mem_fg_protect() {
    [ "${MEM_FG_PROTECT:-1}" != 0 ] || return 0
    mfp_r=${MEMFG_CG%/*}
    [ -f "$mfp_r/memory.swappiness" ] && [ -w "$mfp_r/cgroup.procs" ] || return 0
    mfp_force=0
    mfp_pkg=$1
    if [ "$mfp_pkg" = force ]; then
        mfp_force=1
        mfp_pkg=$2
    fi
    [ -n "$mfp_pkg" ] || rd mfp_pkg "$W/memfg.cur"
    if [ -z "$mfp_pkg" ] && type single_app_active >/dev/null 2>&1 && single_app_active; then
        mfp_pkg=${SINGLE_APP:-}
    fi
    case "$mfp_pkg" in
        ''|home|none|default|com.veradroid.mini|com.veradroid.home|com.veradroid.ime)
            mem_squeeze_open   # 正在压的时候回桌面：马上撤掉上限
            if [ -d "$MEMFG_CG" ] && [ -r "$MEMFG_CG/cgroup.procs" ]; then
                for mfp_id in $(cat "$MEMFG_CG/cgroup.procs" 2>/dev/null); do
                    echo "$mfp_id" > "$mfp_r/cgroup.procs" 2>/dev/null || true
                done
            fi
            rm -f "$W/memfg.vdfg" 2>/dev/null || true
            return 0 ;;
    esac
    # 已经放进去过：不用每轮整套重查。以前这里用 [ -s cgroup.procs ] 判断“组里有进程”，可 cgroup 的文件大小永远是 0，这个判断
    # 从来不成立，看门狗每轮都整套跑一遍（awk 扫全部进程的 cmdline、pidof、cat、几次 grep；走查 12-25 的表：占看门狗进程的 4%）。
    # 改成内建读第一行。应用新起的进程（重启、多进程）靠每 MEM_FG_FULL（6）轮整套查一次补进来；组里空了（应用退了）马上整套查。
    if [ "$mfp_force" != 1 ] && fis "$W/memfg.vdfg" "$mfp_pkg"; then
        _mfp_1=; { read -r _mfp_1 < "$MEMFG_CG/cgroup.procs"; } 2>/dev/null
        # MFP_NONE=1：上次整套查的结果是“没有要放进 vdfg 的进程”（都在 vdkeep 里，Mini 的微信读书就是这样），vdfg 是空的也算安顿好了
        # （走查 0.4.125：Mini 上 vdfg 一直空，_mfp_1 读不到，快路径等于没有）
        if [ -n "$_mfp_1" ] || [ "${MFP_NONE:-0}" = 1 ]; then
            _mfp_e=${MEM_FG_FULL:-6}; case "$_mfp_e" in ''|0|*[!0-9]*) _mfp_e=6 ;; esac
            MFP_N=$(( ${MFP_N:-0} + 1 ))
            [ $((MFP_N % _mfp_e)) != 0 ] && return 0
        fi
    fi
    if [ ! -d "$MEMFG_CG" ]; then
        mkdir "$MEMFG_CG" 2>/dev/null || return 0
        echo 10 > "$MEMFG_CG/memory.swappiness" 2>/dev/null || true
        echo 1 > "$MEMFG_CG/memory.move_charge_at_immigrate" 2>/dev/null || true
    fi
    mfp_pids=$(bg_pkg_pids "$mfp_pkg")
    [ -n "$mfp_pids" ] || mfp_pids=$(pidof "$mfp_pkg" 2>/dev/null)
    mfp_keep=" "
    for mfp_id in $mfp_pids; do
        case "$mfp_id" in ''|*[!0-9]*) continue ;; esac
        if [ -r "$MEMKEEP_CG/cgroup.procs" ] && grep -qx "$mfp_id" "$MEMKEEP_CG/cgroup.procs" 2>/dev/null; then
            continue
        fi
        mfp_keep="$mfp_keep$mfp_id "
    done
    if [ -r "$MEMFG_CG/cgroup.procs" ]; then
        for mfp_old in $(cat "$MEMFG_CG/cgroup.procs" 2>/dev/null); do
            case "$mfp_keep" in *" $mfp_old "*) continue ;; esac
            echo "$mfp_old" > "$mfp_r/cgroup.procs" 2>/dev/null || true
        done
    fi
    for mfp_id in $mfp_keep; do
        grep -qx "$mfp_id" "$MEMFG_CG/cgroup.procs" 2>/dev/null || echo "$mfp_id" > "$MEMFG_CG/cgroup.procs" 2>/dev/null || true
    done
    MFP_NONE=0; [ -n "$mfp_pids" ] && [ "$mfp_keep" = " " ] && MFP_NONE=1     # 有进程、但一个都不用放（都在 vdkeep）
    echo "$mfp_pkg" > "$W/memfg.vdfg" 2>/dev/null || true
    return 0
}

# 锁屏唤醒黄金窗口与短时拉频（移植自完整版第十二棒 #521/#483，加固 KPW3 512MB 单核 #539/#540）：
# 1) wake_boost：解冻前先把 CPU 最低频拉到最高持续 WAKE_BOOST_MS（512MB 默认 4000ms，其它 2500ms），
#    避免 powersave 切回 ondemand 慢爬坡导致解冻换页与刷屏卡顿，到期自动恢复原始 scaling_min_freq。
# 2) wake_in_grace：唤醒后前 WAKE_QUIET_S 秒（512MB 默认 10s，其它 6s）内，后台重任务让出 CPU/内存/I/O。
# 3) reading_active_s：判断最近 N 秒内用户是否正在翻页阅读（同时看 $X/lasttouch 与 $W/lastinput），供后台重任务礼让。
_wake_up_now() {
    _wu_t=
    [ -r "${WAKE_UPTIME:-/proc/uptime}" ] && read -r _wu_t _ < "${WAKE_UPTIME:-/proc/uptime}" 2>/dev/null
    _wu_t=${_wu_t%%.*}
    case "$_wu_t" in ''|*[!0-9]*) _wu_t=$(date +%s 2>/dev/null) ;; esac
    echo "${_wu_t:-0}"
}
# 看门狗醒来时用户刚点过屏幕（多半正在翻页、等画面）：等到离最近一次点按满 TOUCH_QUIET_S（2）秒再做这一轮（翻页卡顿，12-25）。
# 它一轮要起几十个进程，单核机型上和正在出画面的应用、显示桥抢 CPU。最近一次点按看 $W/lastinput 和 $X/lasttouch 的修改时间
# （veradroid-input 的 poke 最多 20 秒写一次：正常阅读速度下每次翻页都会写，连着快翻时只认得出第一下）。最多一共等 6 秒；
# TOUCH_QUIET_S=0 关掉。平时多两次进程（date、stat）。
touch_quiet() {
    case "${TOUCH_QUIET_S:-2}" in 0|''|*[!0-9]*) return 0 ;; esac
    tq_i=0
    while [ $tq_i -lt 3 ]; do
        tq_now=$(date +%s); tq_lt=0
        for tq_t in $(stat -c %Y "$W/lastinput" "$X/lasttouch" 2>/dev/null || stat -f %m "$W/lastinput" "$X/lasttouch" 2>/dev/null); do
            case "$tq_t" in ''|*[!0-9]*) continue ;; esac
            [ "$tq_t" -gt "$tq_lt" ] && tq_lt=$tq_t
        done
        tq_d=$(( tq_lt + ${TOUCH_QUIET_S:-2} - tq_now ))
        { [ "$tq_d" -gt 0 ] && [ "$tq_d" -le "${TOUCH_QUIET_S:-2}" ]; } || return 0
        sleep "$tq_d"; tq_i=$((tq_i + 1))
    done
    return 0
}
wake_quiet_s() {
    if [ -n "${WAKE_QUIET_S:-}" ]; then
        case "$WAKE_QUIET_S" in ''|*[!0-9]*) echo 0 ;; *) echo "$WAKE_QUIET_S" ;; esac
        return 0
    fi
    if lowmem_ram 2>/dev/null; then echo 10; else echo 6; fi
}
wake_mark() {
    _wake_up_now > "$W/wake.up" 2>/dev/null || true
}
# wake_quiet_rem_v：算出的秒数放在 WQ_REM 里，不起进程。看门狗每轮问两次（wake_quiet、wake_in_grace），以前每次都套着
# $(wake_quiet_rem)、$(wake_quiet_s)、$(_wake_up_now) 三层子 shell（走查 12-25 按函数的表：两处合计约占 6%）。
wake_quiet_rem_v() {
    WQ_REM=0
    [ -f "$W/wake.up" ] || return 0
    if [ -n "${WAKE_QUIET_S:-}" ]; then
        case "$WAKE_QUIET_S" in ''|*[!0-9]*) wq_s=0 ;; *) wq_s=$WAKE_QUIET_S ;; esac
    elif lowmem_ram 2>/dev/null; then wq_s=10; else wq_s=6; fi
    [ "$wq_s" -gt 0 ] 2>/dev/null || return 0
    wq_t=; { read -r wq_t < "$W/wake.up"; } 2>/dev/null
    case "$wq_t" in ''|*[!0-9]*) return 0 ;; esac
    wq_n=; [ -r "${WAKE_UPTIME:-/proc/uptime}" ] && { read -r wq_n _ < "${WAKE_UPTIME:-/proc/uptime}"; } 2>/dev/null
    wq_n=${wq_n%%.*}
    case "$wq_n" in ''|*[!0-9]*) wq_n=$(date +%s 2>/dev/null) ;; esac
    case "$wq_n" in ''|*[!0-9]*) return 0 ;; esac
    wq_d=$(( wq_t + wq_s - wq_n ))
    [ "$wq_d" -gt 0 ] && [ "$wq_d" -le 30 ] && WQ_REM=$wq_d
    return 0
}
wake_quiet_rem() { wake_quiet_rem_v; echo "$WQ_REM"; }
wake_in_grace() {
    wake_quiet_rem_v
    [ "$WQ_REM" -gt 0 ] 2>/dev/null
}
wake_boost_dir() {
    wb_d=${WAKE_CPUFREQ_DIR:-/sys/devices/system/cpu/cpu0/cpufreq}
    [ -w "$wb_d/scaling_min_freq" ] && [ -r "$wb_d/scaling_max_freq" ] && { echo "$wb_d"; return 0; }
    return 1
}
wake_boost_heal() {
    [ -f "$W/wboost.orig" ] || return 0
    if [ "$1" != force ] && alive "$W/wboost.pid"; then
        return 0
    fi
    wb_d=; wb_min=; wb_max=
    read -r wb_d wb_min wb_max < "$W/wboost.orig" 2>/dev/null || true
    if [ -n "$wb_d" ] && [ -w "$wb_d/scaling_min_freq" ]; then
        case "$wb_min" in ''|*[!0-9]*) ;; *) echo "$wb_min" > "$wb_d/scaling_min_freq" 2>/dev/null || true ;; esac
    fi
    rm -f "$W/wboost.orig" "$W/wboost.pid" 2>/dev/null || true
    return 0
}
wake_boost() {
    wake_mark
    if [ -n "${WAKE_BOOST_MS:-}" ]; then
        wb_ms=$WAKE_BOOST_MS
    elif lowmem_ram 2>/dev/null; then
        wb_ms=4000
    else
        wb_ms=2500
    fi
    case "$wb_ms" in ''|0|*[!0-9]*) return 0 ;; esac
    alive "$W/wboost.pid" && return 0
    wb_dir=$(wake_boost_dir) || return 0
    read -r wb_max < "$wb_dir/scaling_max_freq" 2>/dev/null
    read -r wb_min < "$wb_dir/scaling_min_freq" 2>/dev/null
    case "$wb_max$wb_min" in ''|*[!0-9]*) return 0 ;; esac
    [ "$wb_min" -lt "$wb_max" ] || return 0
    echo "$wb_dir $wb_min $wb_max" > "$W/wboost.orig" 2>/dev/null || return 0
    echo "$wb_max" > "$wb_dir/scaling_min_freq" 2>/dev/null || { rm -f "$W/wboost.orig"; return 0; }
    (
        usleep $((wb_ms * 1000)) 2>/dev/null || sleep $(( (wb_ms + 999) / 1000 ))
        wake_boost_heal force
    ) </dev/null >/dev/null 2>&1 3>&- &
    echo $! > "$W/wboost.pid" 2>/dev/null || true
    return 0
}
reading_active_s() { # [window_s]：最近 window_s 秒内摸过屏/翻过页返回 0
    ra_w=${1:-30}
    case "$ra_w" in ''|0|*[!0-9]*) return 1 ;; esac
    ra_now=$(date +%s 2>/dev/null || echo 0)
    case "$ra_now" in ''|0|*[!0-9]*) return 1 ;; esac
    ra_lat=0
    for ra_f in "${READ_TOUCH_FILE:-$X/lasttouch}" "${READ_INPUT_FILE:-$W/lastinput}"; do
        [ -e "$ra_f" ] || continue
        ra_m=$(stat -c %Y "$ra_f" 2>/dev/null || stat -f %m "$ra_f" 2>/dev/null || echo 0)
        case "$ra_m" in ''|*[!0-9]*) continue ;; esac
        [ "$ra_m" -gt "$ra_lat" ] && ra_lat=$ra_m
    done
    [ "$ra_lat" -gt 0 ] || return 1
    ra_dt=$((ra_now - ra_lat))
    [ "$ra_dt" -ge 0 ] && [ "$ra_dt" -lt "$ra_w" ]
}

# ---- 读书时把闲着的程序压进 zram（MEM_SQUEEZE，#701）----
# 4.x 内核回收内存时，只要“不活跃的文件页”还够多，就只丢文件页、一点匿名内存都不换出去（get_scan_count 的 SCAN_FILE 分支，
# 这时 swappiness 设成多少都没有用）。512 MB 机型上读书就成了：应用自己的代码和书一遍遍丢掉又重读，桌面、输入法那几十 MB 冷内存
# 却一直占着，zram 空着。#701 的真机日志：文件页重读 760 万次（约 30 GB），zram 只用了三分之一。
# 模拟器（4.1 内核 / 492 MB，tests 之外的手工实验，三轮）：把后台 130 MB 压进 zram 以后，一次翻页从平均 1.0–1.1 秒降到 11 毫秒，
# 缺页从 2.3 万次降到 100–250 次，压一次约 1.6 秒。
# 做法：前台是第三方应用、这一轮（20 秒）文件页重读超过 MEM_SQUEEZE_REFAULT 页，就把桌面 / 输入法 / 缓存着的后台应用临时放进 vdsq 组，
# 组的上限压一下马上撤掉、进程挪回原处。只是换出去，不停、不杀；用到时自己换回来。两次之间至少隔 MEM_SQUEEZE_GAP 秒。
# 闲着的程序腾不出多少（< MEM_SQUEEZE_IDLE_OK KB）时，再把前台应用自己长期不碰的内存也压掉（最多三分之一，vdsf 组；书页位图、打开过的
# 旧页面）：同样因为 SCAN_FILE，内核自己不会去动它们。PW4 模拟器整机（4.1 内核 / 490 MB，合成负载 175 MB 匿名 + 70 MB 文件）：
# 只压闲着的程序 1314 -> 1257 毫秒 / 次（没有用），再压前台 48 MB（179 -> 131 MB）以后回到几毫秒，
# 文件页重读从 168 秒 24 万次降到 80 秒 2300 次；压一次约 1.2 秒。
# 保护：应用到前台满 60 秒才做（不在打开应用的时候添乱）；不低于 MEM_SQUEEZE_FG_MIN KB；同一个应用一次最多 MEM_SQUEEZE_FG_MAX 回。
MEMSQ_CG=${MEMSQ_CG:-/sys/fs/cgroup/memory/vdsq}
MEMSF_CG=${MEMSF_CG:-${MEMSQ_CG%/*}/vdsf}
mem_squeeze_open() { for mq_g in "$MEMSQ_CG" "$MEMSF_CG"; do [ -d "$mq_g" ] && echo -1 > "$mq_g/memory.limit_in_bytes" 2>/dev/null; done; return 0; }
mem_squeeze_release() {
    mem_squeeze_open
    for mq_g in "$MEMSQ_CG" "$MEMSF_CG"; do
        [ -d "$mq_g" ] || continue
        # cgroup 的文件大小永远是 0，不能用 [ -s ] 判断；先整个读出来再挪（边读边挪会漏）
        for mq_id in $(cat "$mq_g/cgroup.procs" 2>/dev/null); do echo "$mq_id" > "${mq_g%/*}/cgroup.procs" 2>/dev/null; done
        # 留在组里的页（根组不收挪过去的账）按普通页对待
        cat "${mq_g%/*}/memory.swappiness" > "$mq_g/memory.swappiness" 2>/dev/null
    done
    return 0
}
mem_squeeze_group() { # 组目录：建好、不设上限、只挪匿名页的账、尽量换出
    [ -d "$1" ] || mkdir "$1" 2>/dev/null || return 1
    echo -1 > "$1/memory.limit_in_bytes" 2>/dev/null
    echo 1 > "$1/memory.move_charge_at_immigrate" 2>/dev/null
    echo 100 > "$1/memory.swappiness" 2>/dev/null
    echo 1 > "$1/memory.oom_control" 2>/dev/null   # 压的那一下正好要内存：等一下，不杀
    return 0
}
# 要压的进程：桌面 / 输入法 / 媒体存储，加上缓存着的后台应用（uid >= 10000、oom_score_adj >= 900）；前台应用和它的子进程不碰
mem_squeeze_pids() { # 前台包名
    mem_keep_on 2>/dev/null || pidof com.veradroid.home com.veradroid.mini com.veradroid.ime 2>/dev/null | tr ' ' '\n'
    pidof android.process.media 2>/dev/null | tr ' ' '\n'
    mq_fg=" $(bg_pkg_pids "$1" | tr '\n' ' ') "
    for mq_p in "${MEMSQ_PROC:-/proc}"/[0-9]*; do
        mq_a=; read -r mq_a < "$mq_p/oom_score_adj" 2>/dev/null
        [ "${mq_a:-0}" -ge 900 ] 2>/dev/null || continue
        case "$mq_fg" in *" ${mq_p##*/} "*) continue ;; esac
        [ "$(stat -c %u "$mq_p" 2>/dev/null || echo 0)" -ge 10000 ] 2>/dev/null && echo "${mq_p##*/}"
    done
}
mem_squeeze_run() { # 前台包名 这一轮的重读页数 前台：0 不动 / 1 先清标记 / 2 可以压了
    mem_squeeze_group "$MEMSQ_CG" || return 0
    mq_n=0; mq_got=0
    for mq_id in $(mem_squeeze_pids "$1" | sort -un); do echo "$mq_id" > "$MEMSQ_CG/cgroup.procs" 2>/dev/null && mq_n=$((mq_n + 1)); done
    mq_u0=$(kui_kb_of "$MEMSQ_CG/memory.usage_in_bytes")
    if [ "$mq_n" -gt 0 ] && [ "$mq_u0" -ge "${MEM_SQUEEZE_MIN_KB:-12288}" ]; then
        mq_l=$((mq_u0 / 4)); [ $mq_l -lt 8192 ] && mq_l=8192
        echo $((mq_l * 1024)) > "$MEMSQ_CG/memory.limit_in_bytes" 2>/dev/null
        mem_squeeze_open
        mq_u1=$(kui_kb_of "$MEMSQ_CG/memory.usage_in_bytes"); mq_got=$((mq_u0 - mq_u1))
        t "memsq: $1 re-read $2 file pages in one round: $mq_n idle processes $mq_u0 KB -> $mq_u1 KB resident"
    fi
    mem_squeeze_release
    [ "$mq_got" -lt "${MEM_SQUEEZE_IDLE_OK:-40960}" ] && case "${3:-0}" in 1) mem_squeeze_mark "$1" ;; 2) mem_squeeze_fg "$1" "$2" ;; esac
    return 0
}
# 应用自己的内存分两步压（#682：以前直接压三分之一。内核平时不扫匿名页，“用过”的标记全亮着，分不出冷热，把翻页要用的也压了出去：
# KO3 真机压掉 38 MB 后，下一次翻页换回 53 MB、7–8 秒）：
#   1) 清掉它的“用过”标记，记下时间；2) 用户又翻了几页以后看 smaps，这期间没碰过的才是冷的，只压冷的八成，冷的不多就不压。
# 要写 1（全部页）：Java 堆是带文件名的私有映射，写 2 会跳过它。压完还看换回来多少（mem_squeeze_check），多了这个应用就不再压。
mem_squeeze_mark() { # 前台包名：清标记
    mq_n=0
    for mq_id in $(bg_pkg_pids "$1"); do echo 1 > "${MEMSQ_PROC:-/proc}/$mq_id/clear_refs" 2>/dev/null && mq_n=$((mq_n + 1)); done
    [ "$mq_n" -gt 0 ] || return 0
    echo "$1 $(date +%s)" > "$W/memsf.mark"
    return 0
}
# 标记以后用户还在操作吗（最近一次摸屏 / 按键比标记晚 MEM_SQUEEZE_MARK_S 秒以上）：停着没翻页的时候什么都像是冷的，不能算
mem_squeeze_marked() { # 前台包名：0 = 可以量冷热了；1 = 还没标记；2 = 标记了，还要等
    mq_mp=; mq_mt=; { read -r mq_mp mq_mt < "$W/memsf.mark"; } 2>/dev/null
    [ "$mq_mp" = "$1" ] && [ -n "$mq_mt" ] || return 1
    for mq_tt in $(stat -c %Y "$W/lastinput" "$X/lasttouch" 2>/dev/null); do
        [ "$mq_tt" -ge $((mq_mt + ${MEM_SQUEEZE_MARK_S:-25})) ] 2>/dev/null && return 0
    done
    return 2
}
mem_squeeze_cold() { # 进程号…：没碰过的匿名内存（KB）。一段映射里文件页和匿名页混着时按“碰过”算
    for mq_id in "$@"; do cat "${MEMSQ_PROC:-/proc}/$mq_id/smaps" 2>/dev/null; done |
        awk '$1 == "Referenced:" { r = $2 } $1 == "Anonymous:" { if ($2 > r) c += $2 - r } END { printf "%d", c }'
}
mem_squeeze_fg() { # 前台包名 这一轮的重读页数
    mq_pp=$(bg_pkg_pids "$1"); mq_cold=$(mem_squeeze_cold $mq_pp); rm -f "$W/memsf.mark"
    mq_cut=$((mq_cold * 4 / 5))
    if [ "$mq_cut" -lt "${MEM_SQUEEZE_FG_COLD:-12288}" ]; then t "memsq: $1 itself: only $mq_cold KB untouched since the mark, left alone"; return 0; fi
    mem_squeeze_group "$MEMSF_CG" || return 0
    mq_n=0
    for mq_id in $mq_pp; do echo "$mq_id" > "$MEMSF_CG/cgroup.procs" 2>/dev/null && mq_n=$((mq_n + 1)); done
    mq_u0=$(kui_kb_of "$MEMSF_CG/memory.usage_in_bytes"); mq_l=$((mq_u0 - mq_cut))
    [ $mq_l -lt $((mq_u0 * 2 / 3)) ] && mq_l=$((mq_u0 * 2 / 3))
    if [ "$mq_n" -gt 0 ] && [ "$mq_l" -ge "${MEM_SQUEEZE_FG_MIN:-65536}" ]; then
        # 压之前再看一眼：这会儿已经回桌面 / 换了应用就算了
        mq_f=; { read -r mq_f < "$W/memfg.cur"; } 2>/dev/null
        if [ "$mq_f" = "$1" ]; then
            echo $((mq_l * 1024)) > "$MEMSF_CG/memory.limit_in_bytes" 2>/dev/null
            mem_squeeze_open
            mq_u1=$(kui_kb_of "$MEMSF_CG/memory.usage_in_bytes")
            t "memsq: $1 itself $mq_u0 KB -> $mq_u1 KB resident ($mq_cold KB untouched)"
            read -r mq_t _ < "${WIFI_UPTIME:-/proc/uptime}" 2>/dev/null
            echo "$1 ${mq_t%%.*} $(mem_squeeze_in) $(((mq_u0 - mq_u1) / 4))" > "$W/memsf.out"
        fi
    fi
    mem_squeeze_release
    mq_f=; { read -r mq_f < "$W/memfg.cur"; } 2>/dev/null
    [ "$mq_f" = "$1" ] && mem_fg_protect force "$1"   # 还在前台：放回前台保护组
    return 0
}
mem_squeeze_in() { # 换回来的总页数
    while read -r mq_k mq_v; do [ "$mq_k" = pswpin ] && { echo "$mq_v"; return 0; }; done < "${MEMSQ_VMSTAT:-/proc/vmstat}" 2>/dev/null
    echo 0
}
# 压完一分钟后看账：换回来的超过压出去的一半，说明压错了，这个应用这次开机不再压。已经切走的不算（回桌面本来就要换回来）
mem_squeeze_check() { # 现在的前台 现在的时间
    mq_op=; { read -r mq_op mq_ot mq_oi mq_on < "$W/memsf.out"; } 2>/dev/null
    [ -n "$mq_op" ] || return 0
    [ "$1" = "$mq_op" ] || { rm -f "$W/memsf.out"; return 0; }
    [ $(($2 - ${mq_ot:-0})) -ge 60 ] || return 0
    rm -f "$W/memsf.out"
    mq_b=$(($(mem_squeeze_in) - ${mq_oi:-0}))
    if [ "$mq_b" -gt $((${mq_on:-0} / 2)) ]; then
        _MEMSF_BAD="${_MEMSF_BAD:-} $1 "
        t "memsq: $1: $mq_b of $mq_on pages came back within $(($2 - mq_ot)) s, not squeezing this app again"
    else t "memsq: $1: $mq_b of $mq_on pages came back within $(($2 - mq_ot)) s"; fi
    return 0
}
kui_kb_of() { kk_v=0; read -r kk_v < "$1" 2>/dev/null; echo $((${kk_v:-0} / 1024)); }
# watchdog 每轮调一次（20 秒）；平时只读一遍 /proc/vmstat，不起子进程
mem_squeeze_tick() {
    [ "${MEM_SQUEEZE:-1}" != 0 ] && lowmem_ram 2>/dev/null && [ -f "${MEMSQ_CG%/*}/memory.swappiness" ] || return 0
    # 上一次还在压：等它；中途被杀掉的：把上限撤掉、进程挪回去
    if [ -f "$W/memsq.pid" ]; then
        mq_o=; read -r mq_o < "$W/memsq.pid" 2>/dev/null
        [ -n "$mq_o" ] && kill -0 "$mq_o" 2>/dev/null && return 0
        rm -f "$W/memsq.pid"; mem_squeeze_release
    fi
    read -r mq_t _ < "${WIFI_UPTIME:-/proc/uptime}" 2>/dev/null; mq_t=${mq_t%%.*}
    mq_f=; { read -r mq_f < "$W/memfg.cur"; } 2>/dev/null
    [ "$mq_f" = "${_MEMSF_P:-}" ] || { _MEMSF_P=$mq_f; _MEMSF_T0=$mq_t; _MEMSF_N=0; rm -f "$W/memsf.mark"; }
    [ -f "$W/memsf.out" ] && mem_squeeze_check "$mq_f" "$mq_t"
    mq_c=
    while read -r mq_k mq_v; do
        case "$mq_k" in workingset_refault|workingset_refault_file) mq_c=$mq_v; break ;; esac
    done < "${MEMSQ_VMSTAT:-/proc/vmstat}" 2>/dev/null
    [ -n "$mq_c" ] || return 0
    mq_pc=${_MEMSQ_LAST:-}; _MEMSQ_LAST=$mq_c
    [ -n "$mq_pc" ] || return 0
    mq_d=$((mq_c - mq_pc))
    [ "$mq_d" -ge "${MEM_SQUEEZE_REFAULT:-1500}" ] || return 0
    case "$mq_f" in ''|home|com.veradroid.*) return 0 ;; esac
    [ -n "${_MEMSQ_T:-}" ] && [ $((mq_t - _MEMSQ_T)) -lt "${MEM_SQUEEZE_GAP:-120}" ] && return 0
    # zram 剩得不多就不压（省得压到闪存上的换页文件里去）
    mq_s=$(awk '/zram/ { s += $3 - $4 } END { print int(s / 1024) }' "${MEMSQ_SWAPS:-/proc/swaps}" 2>/dev/null)
    [ "${mq_s:-0}" -ge "${MEM_SQUEEZE_ZRAM_MB:-64}" ] || return 0
    _MEMSQ_T=$mq_t
    mq_g1=0
    # 应用自己的内存：到前台满 MEM_SQUEEZE_FG_S（600）秒才压。以前满 60 秒就压：真机日志里微信读书刚启动 5 分钟内压的 5 次，4 次一分钟内
    # 大量换回（最多一次压出去 593 页、换回 12448 页，翻页卡 2–6 秒）——书、评论还在陆续用起来，这时分不出冷热（#815 的机器）。
    if [ "${MEM_SQUEEZE_FG:-1}" != 0 ] && [ $((mq_t - _MEMSF_T0)) -ge "${MEM_SQUEEZE_FG_S:-600}" ] && [ "$_MEMSF_N" -lt "${MEM_SQUEEZE_FG_MAX:-3}" ]; then
        case "${_MEMSF_BAD:-}" in *" $mq_f "*) ;; *)
            mem_squeeze_marked "$mq_f"
            case $? in
                0) mq_g1=2; _MEMSF_N=$((_MEMSF_N + 1)) ;;
                1) mq_g1=1; _MEMSQ_T=$((mq_t + 40 - ${MEM_SQUEEZE_GAP:-120})) ;;   # 清完标记 40 秒后就可以来看，不用等满间隔
                2) _MEMSQ_T=$((mq_t + 40 - ${MEM_SQUEEZE_GAP:-120})) ;;
            esac ;;
        esac
    fi
    # 应用刚到前台、这次还轮不到压它：满 60 秒就可以再来一次，不用等满间隔
    [ $((mq_t - _MEMSF_T0)) -lt 60 ] && _MEMSQ_T=$((_MEMSF_T0 + 60 - ${MEM_SQUEEZE_GAP:-120}))
    ( mem_squeeze_run "$mq_f" "$mq_d" "$mq_g1" ) 2>/dev/null 3>&- &   # 标准输出就是运行日志：别关，memsq 那一行要写进去
    echo $! > "$W/memsq.pid"
    return 0
}

# ---- 切换应用冻结后台（BG_FREEZE，默认关；实验开关）----
# 2026-11-25 用户诊断（PW6 微信读书）实证：Android 7.1 没有内核/AMS 级应用冻结协同，切走 1 秒直接 SIGSTOP
# 会打断 onStop/SQLite 提交（Activity stop timeout），60 秒内 TIME_TICK 广播必然触发 BroadcastQueue ANR 被 system_server
# SIGKILL，导致微信读书下载卡住与缓存书籍丢失（WRBook-wal 恢复 917 帧）。因此默认关闭；手动开启时也至少等待 BG_FREEZE_DELAY（15s）。
bg_pkg_pids() {
    awk -v p="$1" 'FNR == 1 { sub(/\0.*/, ""); if ($0 == p || index($0, p ":") == 1) { f = FILENAME; sub(/^\/proc\//, "", f); sub(/\/cmdline$/, "", f); print f } }' /proc/[0-9]*/cmdline 2>/dev/null
}
# 进程保护检查：任一子进程 oom_score_adj <= 200（前台 / 可见 / 可感知如前台服务 TTS、下载）即跳过冻结/停止
bg_pids_protected() {
    for bp_id in $1; do
        [ -r "/proc/$bp_id/oom_score_adj" ] || continue
        bp_adj=$(cat "/proc/$bp_id/oom_score_adj" 2>/dev/null)
        case "$bp_adj" in ''|*[!0-9-]*) continue ;; esac
        [ "$bp_adj" -le 200 ] 2>/dev/null && return 0
    done
    return 1
}
# 音频 / 下载活跃检查（与 idle.sh / wifi_idle_tick 保持一致：VD_AUDIO=1 或音频标志，或 dl.active 35 秒内活跃）
bg_audio_active() {
    [ "${VD_AUDIO:-0}" != 0 ] || [ -f "$W/audio.active" ]
}
bg_dl_active() {
    [ -f "$W/dl.active" ] || return 1
    bd_mt=$(stat -c %Y "$W/dl.active" 2>/dev/null || stat -f %m "$W/dl.active" 2>/dev/null || echo 0)
    bd_now=$(date +%s)
    [ $((bd_now - bd_mt)) -lt 35 ] 2>/dev/null
}
bg_freeze_skip() {
    case "$1" in ""|home|com.veradroid.*|android|com.android.*) return 0 ;; esac
    appprof_valid_pkg "$1" 2>/dev/null || return 0
    [ "$(mem_knob "$1" KEEPALIVE)" = 1 ] && return 0
    case ",${IDLE_FREEZE_EXCLUDE:-}," in *",$1,"*) return 0 ;; esac
    return 1
}
memfg_lock() {
    ml_self=$$; [ -r /proc/self/stat ] && read -r ml_self _ < /proc/self/stat 2>/dev/null || true
    ml_i=0
    while ! mkdir "$W/memfg.lock" 2>/dev/null; do
        rd ml_lp "$W/memfg.lock/pid"
        ml_stale=0
        if [ -n "$ml_lp" ] && ! kill -0 "$ml_lp" 2>/dev/null; then
            ml_stale=1
        else
            ml_mt=$(stat -c %Y "$W/memfg.lock" 2>/dev/null || stat -f %m "$W/memfg.lock" 2>/dev/null || echo 0)
            ml_now=$(date +%s)
            [ "$ml_mt" -gt 0 ] 2>/dev/null && [ $((ml_now - ml_mt)) -ge 15 ] 2>/dev/null && ml_stale=1
        fi
        if [ "$ml_stale" = 1 ]; then
            rm -rf "$W/memfg.lock" 2>/dev/null
            continue
        fi
        ml_i=$((ml_i + 1))
        [ "$ml_i" -ge 40 ] && return 1
        usleep 50000 2>/dev/null || sleep 1
    done
    echo "$ml_self" > "$W/memfg.lock/pid" 2>/dev/null
    return 0
}
memfg_unlock() {
    rm -rf "$W/memfg.lock" 2>/dev/null || true
}
bg_thaw_locked() {
    bt_p=$1
    [ -n "$bt_p" ] || return 0
    [ -s "$W/memfg.frozen" ] && grep -qxF "$bt_p" "$W/memfg.frozen" 2>/dev/null || return 0
    bt_pids=$(bg_pkg_pids "$bt_p")
    [ -n "$bt_pids" ] && kill -CONT $bt_pids 2>/dev/null
    _bp=$$; [ -r /proc/self/stat ] && read -r _bp _ < /proc/self/stat 2>/dev/null || true
    awk -v p="$bt_p" '$0 != p' "$W/memfg.frozen" > "$W/memfg.frozen.tmp.$_bp" 2>/dev/null && mv -f "$W/memfg.frozen.tmp.$_bp" "$W/memfg.frozen"
    [ -n "$bt_pids" ] && t "bgfreeze: thawed $bt_p"
    return 0
}
bg_thaw() {
    [ -n "$1" ] || return 0
    [ -s "$W/memfg.frozen" ] || return 0
    if memfg_lock; then
        bg_thaw_locked "$1"
        memfg_unlock
    else
        bg_thaw_locked "$1"
    fi
    return 0
}
bg_thaw_all_locked() {
    [ -s "$W/memfg.frozen" ] || { rm -f "$W/memfg.frozen"; return 0; }
    while read -r bta_p; do
        [ -n "$bta_p" ] || continue
        bta_pids=$(bg_pkg_pids "$bta_p")
        [ -n "$bta_pids" ] && kill -CONT $bta_pids 2>/dev/null
    done < "$W/memfg.frozen"
    rm -f "$W/memfg.frozen"
    t "bgfreeze: thawed all background apps"
    return 0
}
bg_thaw_all() {
    [ -s "$W/memfg.frozen" ] || { rm -f "$W/memfg.frozen"; return 0; }
    if memfg_lock; then
        bg_thaw_all_locked
        memfg_unlock
    else
        bg_thaw_all_locked
    fi
    return 0
}
bg_freeze_sweep() {
    if [ "${BG_FREEZE:-0}" != 1 ]; then bg_thaw_all; return 0; fi
    bg_audio_active && return 0
    bg_dl_active && return 0
    [ -s "$W/memfg.bg" ] || return 0
    memfg_lock || return 0
    _bfp=$$; [ -r /proc/self/stat ] && read -r _bfp _ < /proc/self/stat 2>/dev/null || true
    bf_now=$(date +%s); bf_delay=${BG_FREEZE_DELAY:-15}
    if [ -s "$W/memfg.bg" ]; then
        while read -r bf_p bf_t; do
            rd bf_cur "$W/memfg.cur"
            [ "$bf_p" = "$bf_cur" ] && continue
            bg_freeze_skip "$bf_p" && continue
            [ -n "$bf_t" ] && [ $((bf_now - bf_t)) -lt "$bf_delay" ] 2>/dev/null && continue
            [ -s "$W/memfg.frozen" ] && grep -qxF "$bf_p" "$W/memfg.frozen" 2>/dev/null && continue
            bf_pids=$(bg_pkg_pids "$bf_p")
            [ -n "$bf_pids" ] || continue
            bg_pids_protected "$bf_pids" && continue
            [ "$bf_p" = "$(cat "$W/memfg.cur" 2>/dev/null)" ] && continue
            # 先更新记录再 SIGSTOP，防止刚 STOP 未落盘时应用切回前台导致 bg_thaw 漏解冻
            echo "$bf_p" >> "$W/memfg.frozen"
            if ! kill -STOP $bf_pids 2>/dev/null; then
                awk -v p="$bf_p" '$0 != p' "$W/memfg.frozen" > "$W/memfg.frozen.tmp.$_bfp" 2>/dev/null && mv -f "$W/memfg.frozen.tmp.$_bfp" "$W/memfg.frozen"
                continue
            fi
            # 二次复核：若在落盘与 SIGSTOP 间隙已切回前台，立刻解冻
            if [ "$bf_p" = "$(cat "$W/memfg.cur" 2>/dev/null)" ]; then
                kill -CONT $bf_pids 2>/dev/null
                bg_thaw_locked "$bf_p"
                continue
            fi
            t "bgfreeze: froze $bf_p ($(echo "$bf_pids" | wc -w | tr -d ' ') procs)"
        done < "$W/memfg.bg"
    fi
    memfg_unlock
    return 0
}

# 前台变了：立刻解冻新前台应用；记下上一个应用离开的时间（BG_STOP / BG_FREEZE 用），回桌面时顺便核对 vdkeep
mem_fg() {
    mf_new=$1; mf_locked=0; mf_changed=0; mf_sched=0
    memfg_lock && mf_locked=1
    rd mf_old "$W/memfg.cur"
    bg_thaw_locked "$mf_new"
    if [ "$mf_new" != "$mf_old" ]; then
        mf_changed=1
        echo "$mf_new" > $W/memfg.cur
        _bp=$$; [ -r /proc/self/stat ] && read -r _bp _ < /proc/self/stat 2>/dev/null || true
        if [ -n "$mf_old" ] && [ "$mf_old" != home ]; then
            { awk -v p="$mf_old" '$1 != p' $W/memfg.bg 2>/dev/null; echo "$mf_old $(date +%s)"; } > "$W/memfg.bg.tmp.$_bp" && mv -f "$W/memfg.bg.tmp.$_bp" $W/memfg.bg
        fi
        [ -f $W/memfg.bg ] && awk -v p="$mf_new" '$1 != p' $W/memfg.bg > "$W/memfg.bg.tmp.$_bp" 2>/dev/null && mv -f "$W/memfg.bg.tmp.$_bp" $W/memfg.bg
        [ "${BG_FREEZE:-0}" = 1 ] && [ -s "$W/pid" ] && [ -s "$W/memfg.bg" ] && mf_sched=1
    fi
    [ "$mf_locked" = 1 ] && memfg_unlock
    [ "$mf_changed" = 1 ] || return 0
    wifi_idle_wake
    mem_fg_protect "$mf_new"
    [ "$mf_new" = home ] && mem_keep_tick
    if [ "$mf_sched" = 1 ]; then
        ( sleep "${BG_FREEZE_DELAY:-15}"; bg_freeze_sweep ) </dev/null >/dev/null 2>&1 &
    fi
    return 0
}

# 合并表（$X/appprof："<包名> b|u|ub <spec>"）里某个键的值：mem_knob <包名> <键>（只认精确的包名行）
mem_knob() { awk -v p="$1" -v k="$2" '$1 == p { n = split($3, a, ";"); for (i = 1; i <= n; i++) if (index(a[i], k "=") == 1) { print substr(a[i], length(k) + 2); exit } }' $X/appprof 2>/dev/null; }
# 某个键等于某个值的包：mem_knob_pkgs KEEPALIVE 1
mem_knob_pkgs() { awk -v k="$1" -v v="$2" '{ n = split($3, a, ";"); for (i = 1; i <= n; i++) if (a[i] == k "=" v) print $1 }' $X/appprof 2>/dev/null | grep -v '\*$'; }

# 桌面“应用优化”页上宿主管的选项：写 $X/appknobs.d/mem，appprof_publish 拼进 $X/appknobs
# （格式见 VeraHome AppDisplayActivity.Knob："键|标题|标签=值,..."，“跟随”桌面自己加）
mem_knobs() {
    mkdir -p $X/appknobs.d 2>/dev/null || return 0
    { echo "KEEPALIVE|保持后台（不被清理、不换出内存）|关=0,开=1"
      echo "BGSTOP|离开后自动停止（省内存）|不停=0,5 分钟=5,15 分钟=15,30 分钟=30,60 分钟=60"; } > $X/appknobs.d/mem.tmp 2>/dev/null &&
        chmod 644 $X/appknobs.d/mem.tmp && mv -f $X/appknobs.d/mem.tmp $X/appknobs.d/mem
    return 0
}

# 后台定时停止（watchdog 每 20 秒；冻结 / 屏保时 watchdog 不调用）。这个应用自己的 BGSTOP（分钟，0 = 不停）优先；
# 没设的看全局 BG_STOP_MIN + BG_STOP_APPS。KEEPALIVE=1 的永远不停。
bg_stop_tick() {
    [ -s $W/memfg.bg ] || return 0
    bg_audio_active && return 0
    bg_dl_active && return 0
    bs_now=$(date +%s); rd bs_cur "$W/memfg.cur"
    while read -r bs_p bs_t; do
        case "$bs_p" in home|com.veradroid.mini|com.veradroid.ime|"$bs_cur") continue ;; esac
        appprof_valid_pkg "$bs_p" 2>/dev/null || continue
        [ "$(mem_knob "$bs_p" KEEPALIVE)" = 1 ] && continue
        bs_m=$(mem_knob "$bs_p" BGSTOP)
        if [ -z "$bs_m" ]; then
            case ",$BG_STOP_APPS," in *",$bs_p,"*) bs_m=${BG_STOP_MIN:-0} ;; *) continue ;; esac
        fi
        [ "$bs_m" -gt 0 ] 2>/dev/null || continue
        [ $((bs_now - bs_t)) -ge $((bs_m * 60)) ] 2>/dev/null || continue
        bs_pids=$(bg_pkg_pids "$bs_p")
        [ -n "$bs_pids" ] && bg_pids_protected "$bs_pids" && continue
        bg_thaw "$bs_p"
        if type adb_sh_t >/dev/null 2>&1; then adb_sh_t 15 "am force-stop $bs_p"; else adb_sh "am force-stop $bs_p"; fi >/dev/null 2>&1 && t "bgstop: $bs_p stopped ($(( (bs_now - bs_t) / 60 )) min in background)"
        echo "$bs_p" >> $W/memfg.stopped
    done < $W/memfg.bg
    if [ -s $W/memfg.stopped ]; then
        _bp=$$; [ -r /proc/self/stat ] && read -r _bp _ < /proc/self/stat 2>/dev/null || true
        if memfg_lock; then
            awk 'NR == FNR { s[$1] = 1; next } !($1 in s)' $W/memfg.stopped $W/memfg.bg > "$W/memfg.bg.tmp.$_bp" 2>/dev/null && mv -f "$W/memfg.bg.tmp.$_bp" $W/memfg.bg
            memfg_unlock
        fi
        rm -f $W/memfg.stopped
    fi
    return 0
}

# ---- 开机自启（BOOT_BLOCK）----
# 不动的包：自己的、闹钟 / 日历 / 待办 / 提醒类（按包名猜），加上 BOOT_ALLOW（逗号分隔）
boot_block_allowed() {
    case "$1" in com.veradroid.*|android|com.android.*) return 0 ;; esac
    case "$1" in *clock*|*alarm*|*calendar*|*reminder*|*todo*|*ticktick*|*tasks*|*timer*) return 0 ;; esac
    case "$1" in com.ichi2.anki|com.microsoft.todos) return 0 ;; esac     # 复习 / 待办提醒
    case ",$BOOT_ALLOW," in *",$1,"*) return 0 ;; esac
    return 1
}
# dumpsys package r receiver 里 BOOT_COMPLETED / LOCKED_BOOT_COMPLETED 下面列的组件（包名/类名，类名可能以 . 开头）
boot_receivers() {
    adb_sh 'dumpsys package r receiver' 2>/dev/null | tr -d '\r' | awk '
        /^ *[A-Za-z0-9_.]+:$/ { a = $1; sub(/:$/, "", a); on = (a == "android.intent.action.BOOT_COMPLETED" || a == "android.intent.action.LOCKED_BOOT_COMPLETED"); next }
        on && NF >= 2 && $2 ~ /^[A-Za-z0-9_.]+\/[A-Za-z0-9_.$]+$/ { print $2 }' | sort -u
}
# 这个组件现在是不是被（应用或别人）关着：dumpsys package <包> 的 disabledComponents
boot_comp_disabled() {
    adb_sh "dumpsys package $1" 2>/dev/null | tr -d '\r' | awk -v c="$2" '
        /^ *disabledComponents:$/ { on = 1; next } on && /^ *[A-Za-z]+Components:$|^ *[A-Za-z].*:/ { on = 0 }
        on { gsub(/^ +| +$/, ""); if ($0 == c) f = 1 } END { exit !f }'
}
boot_block_apply() {
    bb_l=$SYS/bootblock.list
    if [ "${BOOT_BLOCK:-1}" != 1 ]; then
        [ -s $bb_l ] || return 0
        while read -r bb_c; do adb_sh "pm enable $bb_c" >/dev/null 2>&1; done < $bb_l
        t "bootblock: re-enabled $(wc -l < $bb_l) boot receivers (BOOT_BLOCK=${BOOT_BLOCK})"; rm -f $bb_l
        return 0
    fi
    bb_3=$(adb_sh 'pm list packages -3' 2>/dev/null | tr -d '\r' | sed -n 's/^package://p')
    [ -n "$bb_3" ] || return 0
    bb_n=0; touch $bb_l
    for bb_c in $(boot_receivers); do
        bb_p=${bb_c%%/*}
        printf '%s\n' "$bb_3" | grep -qx "$bb_p" || continue
        # 用户后来放进 BOOT_ALLOW 的：之前关掉的恢复
        if boot_block_allowed "$bb_p"; then
            grep -qxF "$bb_c" $bb_l && adb_sh "pm enable $bb_c" >/dev/null 2>&1 && { grep -vxF "$bb_c" $bb_l > $bb_l.tmp; mv -f $bb_l.tmp $bb_l; t "bootblock: $bb_c allowed again"; }
            continue
        fi
        # 已经是关着的（应用自己关的，比如 WorkManager 没活时的 RescheduleReceiver）：不碰、不记，恢复时才不会把它打开
        bb_cls=${bb_c#*/}; case "$bb_cls" in .*) bb_cls=$bb_p$bb_cls ;; esac
        grep -qxF "$bb_c" $bb_l || ! boot_comp_disabled "$bb_p" "$bb_cls" || continue
        # 每次开机都重新关一遍（WorkManager 之类会在运行时自己把接收器打开）；记录不重复
        adb_sh "pm disable $bb_c" 2>/dev/null | grep -q 'new state: disabled' || continue
        grep -qxF "$bb_c" $bb_l || { echo "$bb_c" >> $bb_l; bb_n=$((bb_n + 1)); }
    done
    t "bootblock: $(wc -l < $bb_l) third-party boot receivers off ($bb_n new)"
    return 0
}

# ---- Wi-Fi 空闲关闭（WIFI_IDLE_OFF_MIN）----
wifi_idle_tick() {
    [ "${WIFI_IDLE_OFF_MIN:-0}" -gt 0 ] 2>/dev/null || return 0
    type wifi_dev >/dev/null 2>&1 && type wifi_set >/dev/null 2>&1 || return 0
    if [ -f $W/wifi.idleoff ]; then
        # 关掉以后又有人碰屏幕：开回来。以前只在换应用时开，一直在微信读书里看书、想查百科时就上不了网（#101，PW6 2.0.72）
        wi_lt=$(stat -c %Y $X/lasttouch 2>/dev/null || echo 0); wi_ot=$(stat -c %Y $W/wifi.idleoff 2>/dev/null || echo 0)
        if [ "$wi_lt" -gt "$wi_ot" ] 2>/dev/null; then
            rm -f $W/wifi.idleoff $W/wifi.idle
            wifi_set 1 && t "wifi: back on (screen touched after idle off)"
        fi
        return 0
    fi
    [ -f $W/fwd.id ] && { rm -f $W/wifi.idle; return 0; }       # 传书网页开着
    [ -f $W/dl.active ] && [ $(( $(date +%s) - $(stat -c %Y $W/dl.active 2>/dev/null || echo 0) )) -lt 35 ] && { rm -f $W/wifi.idle; return 0; }   # 下载进行中不关 Wi-Fi
    wi_d=$(wifi_dev); wi_now=$(cut -d. -f1 /proc/uptime)
    [ -d /sys/class/net/$wi_d ] || return 0
    wi_b=$(( $(cat /sys/class/net/$wi_d/statistics/rx_bytes 2>/dev/null || echo 0) + $(cat /sys/class/net/$wi_d/statistics/tx_bytes 2>/dev/null || echo 0) ))
    set -- $(cat $W/wifi.idle 2>/dev/null)        # 上次采样时间 字节数 开始空闲的时间
    if [ -z "$1" ]; then echo "$wi_now $wi_b $wi_now" > $W/wifi.idle; return 0; fi
    wi_dt=$((wi_now - $1)); wi_since=$3
    if [ "$wi_b" -lt "$2" ] 2>/dev/null; then
        wi_since=$wi_now
    elif [ $wi_dt -gt 0 ] && [ $(( (wi_b - $2) / wi_dt )) -ge ${WIFI_IDLE_BPS:-512} ]; then
        wi_since=$wi_now
    fi
    echo "$wi_now $wi_b $wi_since" > $W/wifi.idle
    # 人还在用（这段时间里碰过屏幕，比如一直在翻页看书）：网络再闲也不关，免得要联网时 Wi-Fi 已经没了
    wi_lt=$(stat -c %Y $X/lasttouch 2>/dev/null || echo 0)
    [ $(( $(date +%s) - wi_lt )) -lt $((WIFI_IDLE_OFF_MIN * 60)) ] 2>/dev/null && return 0
    if [ $((wi_now - wi_since)) -ge $((WIFI_IDLE_OFF_MIN * 60)) ]; then
        wifi_set 0 && { touch $W/wifi.idleoff; rm -f $W/wifi.idle; t "wifi: idle ${WIFI_IDLE_OFF_MIN} min, turned off (on again at the next app switch)"; }
    fi
    return 0
}
wifi_idle_wake() {
    [ -f $W/wifi.idleoff ] || return 0
    rm -f $W/wifi.idleoff $W/wifi.idle
    type wifi_set >/dev/null 2>&1 && wifi_set 1 && t "wifi: back on (app switch after idle off)"
    return 0
}

# park 时盯一下前台应用（#421，OA2 512 MB + 微信读书 2.1.2 真机）：框架（cvm）留在内存里照常跑，内存只有四百多兆时
# 它和微信读书抢内存、来回换页，微信读书主线程卡住超过 10 秒就被判 ANR 杀掉（一分钟一次，用户进不去）。
# 一次 park 期间出现 KUI_PARK_ANR_MAX（默认 2）个新的应用 ANR 就记下 $SYS/kui-park.bad：以后这台机器的 auto 回到以前的 stop
# （框架停掉、腾出内存）。这次进入不改（框架已经在跑），回 Kindle 再进来就生效。删掉这个文件或 KUI_PARK=1 不会自动清它。
# 放在 memkeep.sh：监视循环（watchdog.sh）的进程里没有加载 framework.sh（那个只在 boot/framework.sh 里用），$FWD 就是 $W/fw
# “回 Kindle 更快”（用户选的 KINDLE_UI=freeze / keep）在低内存机型上的自动退回，和下面 park 的保护同理：这个模式让 Kindle 的框架
# 留在内存里，Android 少约 50 MB。进 Android 以后前台应用 ANR 满 KUI_FAST_ANR_MAX（默认 2）次，说明这台机器吃不消：
# 记下 $SYS/kui-fast.bad，下次启动起回到默认方式（settings.sh kindle_ui_mode）；用户在面板里重新选一次“更快”就清掉再试。
kui_fast_watch() {
    case "${KINDLE_UI:-auto}" in keep|freeze) ;; *) return 0 ;; esac
    lowmem 2>/dev/null || return 0
    [ ! -f "$SYS/kui-fast.bad" ] && [ -f "$FWD/mode" ] || return 0
    rd _rdc "$FWD/mode"; case "$_rdc" in keep|freeze) ;; *) return 0 ;; esac
    _kf_d=$SYS/data/system/dropbox
    [ -d "$_kf_d" ] || return 0
    _kf_n=$(find "$_kf_d" -maxdepth 1 -name 'data_app_anr@*' -newer "$FWD/mode" 2>/dev/null | wc -l)
    [ "$_kf_n" -ge "${KUI_FAST_ANR_MAX:-2}" ] 2>/dev/null || return 0
    echo "$(date '+%F %T') anr=$_kf_n mem=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo)" > "$SYS/kui-fast.bad" 2>/dev/null
    t "fw: fast return: $_kf_n app ANRs while the Kindle framework was kept; this device goes back to the default way from the next start ($SYS/kui-fast.bad)"
}
kui_park_watch() {
    [ -s $W/fw/parked ] && [ ! -f "$SYS/kui-park.bad" ] || return 0
    _kd=$SYS/data/system/dropbox
    [ -d "$_kd" ] || return 0
    _kn=$(find "$_kd" -maxdepth 1 -name 'data_app_anr@*' -newer $W/fw/parked 2>/dev/null | wc -l)
    [ "$_kn" -ge "${KUI_PARK_ANR_MAX:-2}" ] 2>/dev/null || return 0
    echo "$(date '+%F %T') anr=$_kn mem=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo)" > "$SYS/kui-park.bad" 2>/dev/null
    t "fw: park: $_kn app ANRs while the Kindle UI was parked; this device goes back to stopping the framework from the next time on ($SYS/kui-park.bad)"
}

# ---- 画面整体停住时自己恢复（UI_STALL，#660 KS3：微信读书涂鸦用橡皮擦以后整机点什么都没反应，用户只能重启）----
# 那台的现场：微信读书、34 秒后桌面，先后因为“输入派发超时”被判 ANR；两个主线程都闲着（停在 epoll），SurfaceFlinger 半分钟只用了
# 0.2% 的 CPU——应用在等下一帧，下一帧一直不来。根因还没抓到，所以先把现场存进 $W/uistall.txt（诊断包里带上），再重启安卓的界面
# （杀 surfaceflinger，init 会连 zygote 一起重新起，十几秒回到桌面；应用数据不受影响）。
# 四个条件同时满足才算，缺一个就清零：
#   1. UI_STALL_WIN（180）秒内出过“输入派发超时”的 ANR；2. 这一轮里用户还在点屏幕（$W/lastinput）；
#   3. 这一轮 surfaceflinger 用掉的 CPU 不超过 1 个时钟滴答（正常画一帧就不止）；
#   4. 超时的那个应用主线程闲着等事件（epoll）。卡在锁上 / 正在算 / 被停住的是应用自己的问题，重启整个界面不对，归 ANR 那套管。
# 连续 2 轮（看门狗 20 秒一轮）算停住；两个不同的应用先后 ANR 的，1 轮就算。
# 内存小的机型（lowmem）忙着换页时也可能凑齐，重启只会更慢：要连续 3 轮、并且每一轮整机 CPU 至少 60% 闲着（等盘不算闲）才重启，
# 否则只存现场。10 分钟内最多一次，一次启动最多 3 次。
# 平时的开销：比一次目录和标记文件的修改时间（shell 内建，不 fork）。
ui_stall_anr() { # 有没有新的输入超时 ANR：更新 us_anr（最近一次的时间，秒）和 us_two（两个不同应用先后超时 = 1）
    _ua_d=$SYS/data/system/dropbox
    _ua_nl='
'     # 换行放变量里：老机型的 ash（BusyBox 1.28）解析不了 ${x%%换行*}，整个文件都加载不了
    [ -d "$_ua_d" ] || return 0
    [ -f $W/uistall.seen ] || { : > $W/uistall.seen; us_last=$(date +%s); return 0; }
    [ "$_ua_d" -nt $W/uistall.seen ] || return 0
    : > $W/uistall.seen
    for _ua_f in "$_ua_d"/*_anr@*; do
        _ua_t=${_ua_f##*@}; _ua_t=${_ua_t%%.*}; _ua_t=${_ua_t%???}
        case "$_ua_t" in ''|*[!0-9]*) continue ;; esac
        [ "$_ua_t" -gt "${us_last:-0}" ] || continue
        case "$_ua_f" in *.gz) _ua_h=$(gzip -dc "$_ua_f" 2>/dev/null | head -n 12) ;; *) _ua_h=$(head -n 12 "$_ua_f" 2>/dev/null) ;; esac
        case "$_ua_h" in *"Input dispatching timed out"*) ;; *) continue ;; esac
        _ua_p=${_ua_h#*Process: }; _ua_p=${_ua_p%%"$_ua_nl"*}
        us_two=0
        [ -n "$us_anr" ] && [ "$_ua_p" != "$us_app" ] && [ $(( _ua_t - us_anr )) -le 90 ] && us_two=1
        us_anr=$_ua_t; us_app=$_ua_p; us_new=1
    done
    [ -n "$us_anr" ] && [ "$us_anr" -gt "${us_last:-0}" ] && us_last=$us_anr
    return 0
}
ui_stall_waits() { # <进程名>：主线程停在 epoll 上 = 0（等事件）；进程没了、在跑、卡在别处、看不出来 = 1
    for _uw_p in $(pidof "$1" 2>/dev/null); do
        _uw_w=; { read -r _uw_w < "${US_PROC:-/proc}/$_uw_p/wchan"; } 2>/dev/null
        case "$_uw_w" in *epoll*|*ep_poll*) return 0 ;; esac
        case "$_uw_w" in ''|0) _uw_w=; { read -r _uw_w < "${US_PROC:-/proc}/$_uw_p/syscall"; } 2>/dev/null   # 内核没有 wchan：看系统调用号
            case "$_uw_w" in 252\ *|346\ *|0\ *\ *\ 0x10\ *) return 0 ;; esac ;; esac   # 0 = 被冻结 / 信号打断后重来的等待，第三个参数 16 是 Looper 的 epoll
    done
    return 1
}
ui_stall_ticks() { # <pid>：用掉的 CPU（时钟滴答）
    _ut_s=; { read -r _ut_s < "${US_PROC:-/proc}/$1/stat"; } 2>/dev/null || return 1
    set -- ${_ut_s##*) }; echo $(( ${12:-0} + ${13:-0} ))
}
ui_stall_idle() { # 上次调用以来整机 CPU 闲着的百分比 → us_idle（第一次 = 0）
    us_idle=0; _ud_s=; { read -r _ud_s < "${US_PROC:-/proc}/stat"; } 2>/dev/null || return 0
    set -- $_ud_s; [ "$1" = cpu ] || return 0; shift
    _ud_i=${4:-0}; _ud_t=0; for _ud_v in "$@"; do _ud_t=$(( _ud_t + _ud_v )); done
    [ -n "$us_st" ] && [ "$_ud_t" -gt "$us_st" ] && us_idle=$(( (_ud_i - us_si) * 100 / (_ud_t - us_st) ))
    us_st=$_ud_t; us_si=$_ud_i
}
ui_stall_save() { # <surfaceflinger pid>：现场
    {
        echo "== $(date '+%F %T') up=$(cut -d' ' -f1 /proc/uptime) last ANR: $us_app"
        for _uv_p in "$1" $(pidof system_server 2>/dev/null); do
            for _uv_t in "${US_PROC:-/proc}/$_uv_p/task"/*; do
                _uv_c=; { read -r _uv_c < $_uv_t/comm; } 2>/dev/null; _uv_s=; { read -r _uv_s < $_uv_t/stat; } 2>/dev/null; _uv_s=${_uv_s##*) }
                _uv_w=; { read -r _uv_w < $_uv_t/wchan; } 2>/dev/null; _uv_y=; { read -r _uv_y < $_uv_t/syscall; } 2>/dev/null
                echo "$_uv_p/${_uv_t##*/} $_uv_c ${_uv_s%% *} $_uv_w ${_uv_y%% *}"
            done
        done
        echo "-- stacks: surfaceflinger"; adb_sh_t 8 'debuggerd -b $(pidof surfaceflinger)' 2>&1 | head -n 200
        echo "-- input"; adb_sh_t 6 "dumpsys input" 2>&1 | tail -n 90
        echo "-- surfaceflinger"; adb_sh_t 5 "dumpsys SurfaceFlinger" 2>&1 | grep -i 'vsync\|events-delivered\|count=\|hwc_kindle\|last eglSwap\|queued-frames' | head -n 60
        echo "-- log"; adb_sh_t 5 "logcat -d -t 200" 2>&1 | tail -n 200
    } >> $W/uistall.txt 2>/dev/null
    type log_cap >/dev/null 2>&1 && log_cap $W/uistall.txt 131072
}
ui_stall_watch() { # <开机秒数>；看门狗每轮调一次（屏幕亮、没冻结、不在唤醒窗口时）
    [ "${UI_STALL:-1}" = 1 ] && [ -f $W/booted ] || return 0
    case "$1" in ''|*[!0-9]*) return 0 ;; esac
    ui_stall_anr
    [ -n "$us_anr" ] || return 0
    _us_now=$(date +%s)
    if [ $(( _us_now - us_anr )) -gt "${UI_STALL_WIN:-180}" ]; then us_anr=; us_app=; us_two=0; us_n=0; us_pid=; us_st=; return 0; fi
    ui_stall_idle
    _us_p=$(pidof surfaceflinger 2>/dev/null); _us_p=${_us_p%% *}
    [ -n "$_us_p" ] && _us_c=$(ui_stall_ticks "$_us_p") || { us_pid=; return 0; }
    if [ "$_us_p" != "$us_pid" ]; then us_pid=$_us_p; us_cpu=$_us_c; us_at=$_us_now; us_n=0; return 0; fi
    _us_d=$(( _us_c - us_cpu )); _us_since=$us_at; us_cpu=$_us_c; us_at=$_us_now
    _us_i=$(stat -c %Y $W/lastinput 2>/dev/null || stat -f %m $W/lastinput 2>/dev/null || echo 0)
    if [ "$_us_d" -gt 1 ]; then us_n=0; return 0; fi
    [ "$_us_i" -gt "$_us_since" ] && [ "$_us_i" -gt "$us_anr" ] || return 0   # 这一轮没人点屏幕：不算，也不清零
    ui_stall_waits "$us_app" || { us_n=0; return 0; }
    us_n=$(( ${us_n:-0} + 1 )); [ "$us_n" = 1 ] && us_busy=0; [ "$us_idle" -ge 60 ] || us_busy=1
    if lowmem 2>/dev/null; then [ "$us_n" -ge 3 ] || return 0
    else [ "$us_n" -ge 2 ] || [ "$us_two" = 1 ] || return 0; fi
    us_n=0
    [ -n "$us_done" ] && [ $(( $1 - us_done )) -lt 600 ] && return 0
    [ "${us_cnt:-0}" -lt 3 ] || return 0
    us_done=$1; us_cnt=$(( ${us_cnt:-0} + 1 ))
    t "ui stall: no frame while the screen is being touched, last ANR $us_app (two apps: ${us_two:-0}, cpu idle ${us_idle}%); saving the state to $W/uistall.txt"
    ui_stall_save "$_us_p"
    us_anr=; us_app=; us_two=0; us_pid=
    lowmem 2>/dev/null && [ "$us_busy" = 1 ] && { t "ui stall: low-memory device and the CPU was busy, not restarting the Android UI"; return 0; }
    _us_c2=$(ui_stall_ticks "$_us_p") || return 0
    [ $(( _us_c2 - _us_c )) -le "${UI_STALL_SAVE_TICKS:-30}" ] || { t "ui stall: surfaceflinger is drawing again, left alone"; return 0; }
    t "ui stall: restarting the Android UI (surfaceflinger $_us_p)"
    kill -9 "$_us_p" 2>/dev/null
    return 0
}
