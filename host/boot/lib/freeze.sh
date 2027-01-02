# SPDX-License-Identifier: GPL-3.0-or-later
# 冻结 / 解冻：cgroup v1 freezer。启动脚本自己先进组再 fork，容器所有进程从一开始就在组里，
# fork 完立刻回到根组（否则 stop.sh 之类跑在这个组里会被自己冻住）。
# 内核没有 freezer（PW4 / Oasis 3 的 4.1 内核）时退回信号模式：对容器 PID 命名空间里的
# 所有进程发 SIGSTOP / SIGCONT。$FZ 仍建成普通目录，调用方用 [ -d $FZ ] 判断能否冻结。
# 息屏回调可能在 freezer_cleanup 或 /dev/shm 被清掉之后仍触发（用户日志 43312552302：
# can't create .../freezer/vd/freezer.state: nonexistent directory）——freeze/thaw 前一律确保目录在。
# 读小文件不起进程（看门狗一轮里七成的外部命令是 $(cat 小文件)，走查 12-25）。每个用到的文件自己带一份定义：有的库会被单独引用。
# fis <文件> <值>：文件第一行等于这个值（代替 [ "$(cat f 2>/dev/null)" = v ]）；rd <变量> <文件>：第一行读进变量，读不了时变量为空并返回 1。
fis() { _fi=; [ -r "$1" ] && { read -r _fi < "$1"; } 2>/dev/null; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] || return 1; { read -r "$1" < "$2"; } 2>/dev/null; return 0; }
freezer_setup() {
    mkdir -p $W/freezer
    if grep -qw freezer /proc/cgroups 2>/dev/null; then
        grep -q " $W/freezer " /proc/mounts || mount -t cgroup -o freezer freezer $W/freezer || return 1
        echo cgroup > $W/fzmode
    else
        echo signal > $W/fzmode
    fi
    mkdir -p $FZ
}
fz_signal() { fis "$W/fzmode" signal; }
# 组还冻着就先解冻。cgroup v1 的 freezer 层级全机只有一个：完整版和 Mini 各挂各的目录，里面的 vd 其实是同一个组，
# 上一个留下的“已冻结”会带到这一次（KPW6 内核上试过：卸载后换个目录重新挂，vd 还是 FROZEN）。
freezer_ready() {
    fz_signal && return 0
    rd _fr "$FZ/freezer.state"; case "$_fr" in FROZEN|FREEZING) ;; *) return 0 ;; esac
    echo THAWED > $FZ/freezer.state 2>/dev/null
    t "freezer: the group was still frozen while starting Android, thawed it"
}
# 在 freezer 组里起一个后台程序，进程号放在 $FZ_PID（exec 链，号不变）。由子进程自己进组，启动脚本不进：以前是脚本先进组、
# fork 完再出来，组要是冻着，脚本当场被冻住，既不报错也不退出，屏幕停在启动画面，只能长按电源
# （KPW6 2027-01-01 诊断：完整版冻着时启动 Mini，日志停在容器启动前；#850）。
freezer_spawn() {
    _fzt=/dev/null
    freezer_setup && { freezer_ready; fz_signal || _fzt=$FZ/tasks; }
    sh -c 'echo $$ > "$0" 2>/dev/null; exec "$@"' "$_fzt" "$@" </dev/null >>$LOG 2>&1 &
    FZ_PID=$!
}
freezer_state() {   # 输出和以前的 cat 一样；自己不再起 cat（调用的地方多半还套着 $(...)，那一次子 shell 还在）
    if fz_signal; then rd _fzs "$FZ/state" || { echo THAWED; return 0; }
    else rd _fzs "$FZ/freezer.state" || return 1; fi
    [ -n "$_fzs" ] && echo "$_fzs"; return 0
}
# 容器里的所有进程：和容器 init（$W/pid）同一个 PID 命名空间
ns_pids() {
    fis "$W/mode" chroot && { chroot_pids; return 0; }   # 没有 PID 命名空间：按根目录认
    rd ip "$W/pid"; [ -n "$ip" ] || return 0
    ns=$(readlink /proc/$ip/ns/pid 2>/dev/null); [ -n "$ns" ] || return 0
    for d in /proc/[0-9]*; do
        [ "$(readlink $d/ns/pid 2>/dev/null)" = "$ns" ] && echo ${d#/proc/}
    done
}
# slirp4netns（namespace 模式才有；chroot 模式走宿主网络）在 Android 冻结期间也停下：容器里开着的 TCP 连接让它每 0.5 秒醒一次。
net_pause()  { rd sp "$W/slirp.pid"; [ -n "$sp" ] && kill -STOP "$sp" 2>/dev/null; return 0; }
net_resume() { rd sp "$W/slirp.pid"; [ -n "$sp" ] && kill -CONT "$sp" 2>/dev/null; return 0; }
# 触摸前端（veradroid-input）：Android 里所有按下的触点都抬起（docs/vinput-stuck.md）。冻结前 / 解冻前各发一次：冻结期间或之前
# 被手势吞掉的触摸不会在解冻后变成永远按着的触点。写 inject FIFO 用 1<>：没人读也不会阻塞；veradroid-input 没在跑就不写。
vinput_reset() {
    rd _ip "$W/input.pid"
    [ -p $W/inject ] && [ -n "$_ip" ] && kill -0 "$_ip" 2>/dev/null || return 0
    echo "reset ${1:-host}" 1<>$W/inject 2>/dev/null
    return 0
}
# 返回 Kindle 冻结、Kindle 框架又要冷启动（低内存 Mini，settings.sh mini_freeze_return_ok）：冻着的页要让得出来。
# 钉住微信读书的 vdkeep（swappiness 0）这段时间放开到 100，内核按需把它换进 zram；解冻时放回原值（fz_mem_unpark）。
fz_mem_park() {
    _fp_cg=${MEMKEEP_CG:-/sys/fs/cgroup/memory/vdkeep}
    [ -w "$_fp_cg/memory.swappiness" ] || return 0
    [ -f $W/vdkeep.swp ] || cat "$_fp_cg/memory.swappiness" > $W/vdkeep.swp 2>/dev/null
    echo 100 > "$_fp_cg/memory.swappiness" 2>/dev/null && t "freeze: vdkeep swappiness $(cat $W/vdkeep.swp 2>/dev/null) -> 100 while the kindle ui runs"
    return 0
}
fz_mem_unpark() {
    [ -f $W/vdkeep.swp ] || return 0
    _fp_cg=${MEMKEEP_CG:-/sys/fs/cgroup/memory/vdkeep}
    _fp_v=$(cat $W/vdkeep.swp 2>/dev/null); case "$_fp_v" in ''|*[!0-9]*) _fp_v=0 ;; esac
    [ -w "$_fp_cg/memory.swappiness" ] && echo "$_fp_v" > "$_fp_cg/memory.swappiness" 2>/dev/null
    rm -f $W/vdkeep.swp
    return 0
}
# 解冻前把冻着时换进 zram 的页一次读回来（bin/vdswapin，tools/vdswapin.c）：低内存机型上返回 Kindle 期间 system_server / surfaceflinger /
# 前台应用的页大多被换出（PW5 模拟器：system_server 常驻 3 MB、zram 里 24 MB），解冻后每碰一页缺一次页（page-cluster 0，一次一页），
# 系统服务互相等着，解冻后第一个 dumpsys 要 2.5–4.5 秒。冻着的时候在一个循环里按 pagemap 只读换出去的页，进程醒来时页已经在内存里。
# 最多 THAW_SWAPIN_MB（默认 96）MB、MemAvailable 不低于 48 MB。
# 默认关（THAW_SWAPIN=1 打开）：PW5 模拟器上实测没有赚头——读回 29–61 MB 要 2.6–4.1 秒（模拟器解压慢），解冻后第一个 dumpsys
# 还是 2.4–4.0 秒（不开时 2.6–2.9 秒），整段反而更长；真机解压快得多，要在真机上量过再决定。程序不随包发（tools/vdswapin.c），
# 没有 bin/vdswapin 时什么都不做。
thaw_swapin() {
    [ "${THAW_SWAPIN:-0}" = 1 ] && [ -x "$VD/bin/vdswapin" ] || return 0
    rd _rdc "$FZ/freezer.state"; case "$_rdc" in FROZEN|FREEZING) ;; *) return 0 ;; esac
    _tsa=; [ -f $W/appprof.pkg ] && read -r _tsa < $W/appprof.pkg
    case "$_tsa" in ''|home|none|default) _tsa=${SINGLE_APP:-} ;; esac
    case "$_tsa" in ''|none|default|*[!A-Za-z0-9_.]*) _tsa= ;; esac
    t "thaw: $("$VD/bin/vdswapin" -m "${THAW_SWAPIN_MB:-96}" -f 48 system_server surfaceflinger $_tsa 2>/dev/null)"
}
# system_server 停在 T 状态、而系统没有冻结：补发 SIGCONT（看门狗每轮调）。用信号冻结的老机型（3.0 内核，没有 cgroup）上，冻结正在进行时
# 看门狗赶上了会把整个容器又放开，而记号已经写成“冻住了”：整个屏保期间 Android 都在跑，待机耗电、按亮还容易超时
# （12-28 看 70 份诊断：20 台有，34 次里 31 次紧挨着进屏保 / 返回 Kindle）。所以要隔 1 秒两次都是“没冻结 + 还停着”才动
ss_unstick() { # system_server 的 pid
    ssu_i=0
    while :; do
        [ ! -f $W/saver_frozen ] && [ ! -f $W/frozen ] && [ ! -f $W/idlefz ] || return 0
        case "$(freezer_state)" in
            THAWED) ;;
            FREEZING) [ $(($(date +%s) - $(stat -c %Y $FZ/state 2>/dev/null || date +%s))) -gt 30 ] || return 0 ;;     # 冻到一半被打断留下的：照样放开
            *) return 0 ;;
        esac
        ssu_s=; { read -r ssu_s < "${FU_PROC:-/proc}/$1/stat"; } 2>/dev/null
        case "${ssu_s#*) }" in T*) ;; *) return 0 ;; esac
        [ $ssu_i = 1 ] && break
        ssu_i=1; sleep 1
    done
    t "watchdog: system_server ($1) stuck in T state while unfrozen, sending SIGCONT"
    kill -CONT $(ns_pids 2>/dev/null) 2>/dev/null
}
# 冻结那一刻看门狗正好在问 Android（dumpsys）：对方冻着，永远不回话；外面套的 timeout 也没用——TERM 发给 Android 的 sh，它要等
# dumpsys 退出才处理。整个屏保期间看门狗就停在那里，充电时编译、忙完补冻结、电量记录都不做（12-28 PW5 模拟器）。
# 冻结几秒后把看门狗名下还在等的 dumpsys 结束掉（只读查询，下次再问）；settings / pm 这类会写东西的不动，解冻后自己做完。
freeze_unblock() {
    [ -s $W/watchdog.pid ] && { read -r fu_w < $W/watchdog.pid; } 2>/dev/null || return 0
    [ "$(freezer_state)" = FROZEN ] || return 0
    for fu_p in $(pidof dumpsys 2>/dev/null); do
        fu_q=$fu_p; fu_i=0; fu_c=
        while [ $fu_i -lt 6 ] && [ "${fu_q:-0}" -gt 1 ] 2>/dev/null; do
            fu_q=$(awk '/^PPid:/{print $2; exit}' "${FU_PROC:-/proc}/$fu_q/status" 2>/dev/null); fu_i=$((fu_i + 1))
            [ "$fu_q" = "$fu_w" ] || { fu_c="$fu_c $fu_q"; continue; }
            # 用信号冻结的老机型上它和外面的 sh 也被 STOP 了：TERM 要等解冻才生效，所以用 KILL，再让外面的 sh 接着走完
            kill -9 "$fu_p" 2>/dev/null && { [ -n "$fu_c" ] && kill -CONT $fu_c 2>/dev/null; } ; t "freeze: the watchdog was waiting for a dumpsys of the frozen system, ended it (pid $fu_p)"
            break
        done
    done
    return 0
}
android_freeze() {
    freezer_setup || return 1
    type standby_sample >/dev/null 2>&1 && ( standby_sample ) </dev/null >>"${LOG:-/dev/null}" 2>&1 3>&- &   # 冻结后量一次待机电流（energy.sh，#690）
    ( sleep "${FREEZE_UNBLOCK_S:-5}"; freeze_unblock ) </dev/null >>"${LOG:-/dev/null}" 2>&1 3>&- &
    type drain_mark >/dev/null 2>&1 && drain_mark   # 冻结前记下电量，解冻后看这一段掉了多少（energy.sh）
    tm_now 2>/dev/null; [ -n "$TM_NOW" ] && echo "$TM_NOW" > $W/tm.frz 2>/dev/null   # 冻结时刻（开机以来毫秒）：跨过冻结的计时在 timing.log 里标 ~frozen（common.sh tm_log）
    rd _nhp "$W/netheal.pid"; [ -n "$_nhp" ] && { kill "$_nhp" 2>/dev/null; rm -f $W/netheal.pid; }
    vinput_reset freeze
    rm -f $W/idlefz
    # sync 不再挡在冻结前面：真机上它要等镜像文件的脏页全部写完（几十秒），屏保 / 返回 Kindle 都被它拖住。
    # 进程停住以后不会再有新的脏页，放到后台写，结果一样。
    ( sync ) </dev/null >/dev/null 2>&1 &
    if fz_signal; then
        _sp=$(ns_pids)
        [ -n "$_sp" ] || { t "freeze: signal mode found no container pids"; return 1; }
        echo FREEZING > $FZ/state     # 先记下“正在冻结”：看门狗看到停住的 system_server 不要当成卡住（ss_unstick）
        kill -STOP $_sp 2>/dev/null
        usleep 100000
        _sp2=$(ns_pids)
        [ -n "$_sp2" ] && kill -STOP $_sp2 2>/dev/null
        echo FROZEN > $FZ/state
        net_pause
        [ "${FREEZE_POWERSAVE:-1}" != 0 ] && { cpu_gov_set powersave 2>/dev/null || true; }
        return 0
    fi
    wd_release 2>/dev/null
    echo FROZEN > $FZ/freezer.state
    i=0; while [ "$(freezer_state)" != FROZEN ] && [ $i -lt 50 ]; do usleep 100000; i=$((i + 1)); done
    # 5 秒还停在 FREEZING（有进程在不可中断的 IO 里，比如内存紧时换页的 dex2oat）：不能就这么留着。冻住的一半（netd 等）
    # 不回话，没冻住的 system_server 照常发命令，等 60 秒超时、再超时，最后 NativeDaemonTimeoutException 让 system_server
    # 崩掉重启（PW5 5.16 用户诊断 2026-11-21：屏保期间 system_server 还在写日志，netd 卡了 8 分钟）。解冻回来，这次不冻，
    # 返回失败（屏保照样画、显示桥照样挡着；机器真睡下去时整个系统一起停）。
    fz_st=$(freezer_state)
    if [ "$fz_st" != FROZEN ]; then
        echo THAWED > $FZ/freezer.state 2>/dev/null
        t "freeze: still ${fz_st:-unknown} after 5 s, thawed again (android left running, not half frozen)"
        return 1
    fi
    net_pause
    [ "${FREEZE_POWERSAVE:-1}" != 0 ] && { cpu_gov_set powersave 2>/dev/null || true; }
    return 0
}
# 释放异常中断残留的 $FZ/ss 子组（避免 android_thaw_staged 途中被杀后 system_server 永久处于 FROZEN）
ss_release() {
    [ -d "$FZ/ss" ] || return 0
    for _sr_x in $(cat "$FZ/ss/tasks" 2>/dev/null); do echo "$_sr_x" > "$FZ/tasks" 2>/dev/null; done
    echo THAWED > "$FZ/ss/freezer.state" 2>/dev/null
    rmdir "$FZ/ss" 2>/dev/null || true
}
android_thaw() {
    type drain_check >/dev/null 2>&1 && ( sleep 12; drain_check ) </dev/null >>"${LOG:-/dev/null}" 2>&1 3>&- &   # t 写到标准输出：以前丢进 /dev/null，“energy: frozen for …”这一行从来没进过日志
    rm -f $W/idlefz
    # 记下解冻时刻：系统里的 ANR 补丁（android/small-patches.py vdRecentAnr）把解冻后 120 秒内的广播 / 服务超时当成积压，只记一行
    echo 1 > $X/thawed 2>/dev/null || true   # 写一个字节，保证修改时间一定更新
    vinput_reset thaw
    cpu_gov_restore 2>/dev/null || true
    net_resume
    freezer_setup || return 1
    if fz_signal; then
        _at_p=$(ns_pids)
        [ -n "$_at_p" ] && kill -CONT $_at_p 2>/dev/null
        echo THAWED > $FZ/state
        return 0
    fi
    ss_release 2>/dev/null
    wd_hold
    echo THAWED > $FZ/freezer.state 2>/dev/null
    if [ "$(freezer_state)" != THAWED ]; then
        usleep 100000 2>/dev/null || sleep 1
        echo THAWED > $FZ/freezer.state 2>/dev/null
        [ "$(freezer_state)" = THAWED ] || t "thaw: freezer still $(freezer_state) after retry"
    fi
    wd_release_later
}
# 屏保醒来（KINDLE_UI=freeze）：先放应用、过 $1 秒再放 system_server。冻结时 Kindle 的框架也留在内存里，换出去的多，应用解冻后要
# 好几秒才把页面换回来；system_server 一起醒的话，冻结前就在路上（或冻结期间到点）的 TIME_TICK 前台广播 10 秒超时，
# 微信读书被判 ANR、hide_error_dialogs 下直接杀掉（PW4 模拟器 3/3，docs/legacy-perf.md）。system_server 晚几秒醒，
# 这段时间应用自己把冻结前收到的广播处理完、页换回来，它的超时检查也还没跑。
android_thaw_staged() {
    dl=${1:-3}
    vinput_reset thaw
    cpu_gov_restore 2>/dev/null || true
    net_resume
    freezer_setup || return 1
    ss=$(for p in $(ns_pids); do [ "$(cat /proc/$p/comm 2>/dev/null)" = system_server ] && { echo $p; break; }; done)
    [ -n "$ss" ] || { android_thaw; return; }
    if fz_signal; then
        kill -CONT $(ns_pids | grep -vx "$ss") 2>/dev/null
        sleep $dl
        kill -CONT $ss 2>/dev/null
        echo THAWED > $FZ/state
        t "thaw: apps first, system_server ${dl}s later"
        return 0
    fi
    rd _rdc "$FZ/freezer.state"; case "$_rdc" in FROZEN|FREEZING) ;; *) android_thaw; return ;; esac
    wd_hold
    mkdir $FZ/ss 2>/dev/null && echo FROZEN > $FZ/ss/freezer.state 2>/dev/null || { rmdir $FZ/ss 2>/dev/null; android_thaw; return; }
    held=" $(cat $FZ/wd/tasks 2>/dev/null | tr '\n' ' ') "
    for d in /proc/$ss/task/*; do
        case "$held" in *" ${d##*/} "*) continue ;; esac
        echo ${d##*/} > $FZ/ss/tasks 2>/dev/null
    done
    echo THAWED > $FZ/freezer.state
    sleep $dl
    for x in $(cat $FZ/ss/tasks 2>/dev/null); do echo $x > $FZ/tasks 2>/dev/null; done
    echo THAWED > $FZ/ss/freezer.state 2>/dev/null; rmdir $FZ/ss 2>/dev/null
    t "thaw: apps first, system_server ${dl}s later"
    wd_release_later
}
# BH081-5：冻结期间 CLOCK_MONOTONIC 照走。system_server 的 Watchdog 线程一解冻就看到“检查已发出 >60 秒还没完成”，
# 判 OVERDUE 直接杀 system_server（“WATCHDOG KILLING SYSTEM PROCESS: Blocked in handler on ActivityManager”），
# Android 软重启：返回 Kindle 超过 1 分钟再打开，应用全没了、要重新开机 2–6 分钟。
# 解法：解冻前把名为 watchdog 的那个线程单独放进自冻结的子组 $FZ/wd，先解冻其余线程，
# 4 秒后各 Handler 已经跑完积压的检查消息（mCompleted=true），再把它放回去。stop.sh 停 Android 时不分步（要尽快杀掉）。
# 兜底日志：freeze.sh 也会被 stop.sh / sleep.sh 单独 source，那时 common.sh 的 t() 未必已定义
type t >/dev/null 2>&1 || t() { echo "[$(date +%H:%M:%S) up=$(cut -d' ' -f1 /proc/uptime)] $*" >> "${LOG:-/mnt/base-us/system/veradroid-mini/veradroid.log}" 2>/dev/null; }
wd_hold() {
    case "$0" in *stop.sh) return 0 ;; esac
    [ -d $FZ/wd ] && return 0
    rd _rdc "$FZ/freezer.state"; case "$_rdc" in FROZEN|FREEZING) ;; *) return 0 ;; esac
    # 一次 grep 找出来（同完整版：以前每个进程、system_server 的每个线程各起一个 cat，100 多个线程，PW5 真机解冻里约 0.5 秒）。
    # 上次找到的就直接用（pid / tid 还是 system_server / watchdog 才算）
    ss=; wt=; [ -f $W/wd.cache ] && read -r ss wt < $W/wd.cache
    if [ -z "$wt" ] || [ "$(cat /proc/$ss/comm 2>/dev/null)" != system_server ] || [ "$(cat /proc/$ss/task/$wt/comm 2>/dev/null)" != watchdog ]; then
        ss=$(sed 's#^#/proc/#; s#$#/comm#' $FZ/cgroup.procs 2>/dev/null | xargs grep -lx system_server 2>/dev/null | head -n 1)
        ss=${ss#/proc/}; ss=${ss%/comm}
        [ -n "$ss" ] || return 0
        wt=$(grep -lx watchdog /proc/$ss/task/*/comm 2>/dev/null | head -n 1)
        wt=${wt%/comm}; wt=${wt##*/}
        [ -n "$wt" ] || return 0
        echo "$ss $wt" > $W/wd.cache 2>/dev/null
    fi
    mkdir $FZ/wd 2>/dev/null || return 0
    if echo FROZEN > $FZ/wd/freezer.state 2>/dev/null && echo $wt > $FZ/wd/tasks 2>/dev/null; then
        t "thaw: system_server watchdog thread $wt held"
    else
        rmdir $FZ/wd 2>/dev/null; return 0
    fi
}
# 把 wd 子组里的线程放回 $FZ（随父组状态：父组已解冻就解冻，又被冻上就保持冻结），删掉子组
wd_release() {
    [ -d $FZ/wd ] || return 0
    for x in $(cat $FZ/wd/tasks 2>/dev/null); do echo $x > $FZ/tasks 2>/dev/null; done
    echo THAWED > $FZ/wd/freezer.state 2>/dev/null
    rmdir $FZ/wd 2>/dev/null || true
}
# system_server 从启动到现在从交换区 / 磁盘取回过多少次页（/proc/<pid>/stat 第 12 项，所有线程合计）
ss_majflt() { awk '{ print $12; exit }' /proc/$1/stat 2>/dev/null; }
# 至少按住 4 秒；之后每 2 秒看一次 system_server 还在不在大量取回换出去的内存，取完了才放，最多再等 16 秒。
# KPW5 Mini 冻结 38 小时后醒来：固定 4 秒就放，system_server 的页还没换回来，约 12 秒后它和微信读书一起没了、Android 重启
# （看门狗判卡死、写完堆栈再杀，时间正好对上；诊断 2026-12-28）。看门狗晚醒几秒没有别的影响。
# wd.tok：按住期间又冻结、又解冻时，前一次的定时不能提前放掉后一次的
wd_release_later() {
    [ -d $FZ/wd ] || return 0
    _wdt=$(cut -d' ' -f1 /proc/uptime 2>/dev/null); echo "$_wdt" > $W/wd.tok 2>/dev/null
    ( sleep 4; _wdn=4; _wds=; [ -f $W/wd.cache ] && read -r _wds _ < $W/wd.cache
      if [ -n "$_wds" ]; then
          _wda=$(ss_majflt $_wds)
          while [ -n "$_wda" ] && [ $_wdn -lt 20 ]; do
              sleep 2; _wdn=$((_wdn + 2)); _wdb=$(ss_majflt $_wds)
              [ -n "$_wdb" ] && [ $((_wdb - _wda)) -ge 150 ] || break
              _wda=$_wdb
          done
      fi
      [ "$(cat $W/wd.tok 2>/dev/null)" = "$_wdt" ] || exit 0
      wd_release; t "thaw: watchdog thread released after ${_wdn}s" ) </dev/null >>"${LOG:-/mnt/base-us/system/veradroid-mini/veradroid.log}" 2>&1 &
}
freezer_cleanup() {
    wd_release 2>/dev/null
    ss_release 2>/dev/null
    if fz_signal; then
        [ -d $FZ ] && { android_thaw 2>/dev/null; rm -f $FZ/state; rmdir $FZ 2>/dev/null; }
    else
        [ -d $FZ ] && { echo THAWED > $FZ/freezer.state 2>/dev/null; rmdir $FZ 2>/dev/null; }
        grep -q " $W/freezer " /proc/mounts && umount $W/freezer 2>/dev/null
    fi
    rmdir $W/freezer 2>/dev/null
    rm -f $W/fzmode
}
# 安装 APK / dex2oat / patchoat / 后台预编译期间禁止空闲冻结与屏保冻结，避免 540s 预编译超时强杀或 Watchdog 杀 system_server
# 只认“真的在装 / 在编”：预编译工作进程（compile.pid）大部分时间在等（前台应用、内存、电量低于 20%、等解冻……），
# 一等就是几小时。以前（1.54 起）只要它活着就算忙：屏保不冻结 Android、空闲冻结也不做，整夜跑着（PW5 / KT6“更新后掉电快”）。
# 它真在编时 compile.status 是 running（并且进程还在），dex2oat / patchoat 也在跑，下面两条已经认得出来。
pkg_busy() {
    alive $W/installing && return 0
    alive $W/aot.pid && return 0
    [ "$(sed -n 's/^state=//p' $X/ctl/compile.status 2>/dev/null)" = running ] && alive $W/compile.pid && return 0
    type compile_held >/dev/null 2>&1 && compile_held && return 0
    if type compile_session_pending >/dev/null 2>&1; then
        compile_session_pending && return 0
    else
        pb_now=$(date +%s)
        for pb_d in $SYS/data/app/vmdl*.tmp; do
            [ -d "$pb_d" ] || continue
            pb_m=$(stat -c %Y "$pb_d" 2>/dev/null) || continue
            [ $((pb_now - pb_m)) -lt ${COMPILE_SESSION_S:-600} ] && return 0
        done
    fi
    pgrep -x dex2oat >/dev/null 2>&1 && return 0
    pgrep -x patchoat >/dev/null 2>&1 && return 0
    return 1
}
