# SPDX-License-Identifier: GPL-3.0-or-later
# 后台应用降优先级（BG_NICE，docs/legacy-perf.md）。
# Android 平时把后台应用放进 cpu cgroup 的 bg_non_interactive（cpu.shares 52，前台 1024：后台最多分到约 5 %），
# 文石的老固件（i.MX6 + 512 MB）也是这么配的。老机型的 3.0 / 4.1 内核没有 CONFIG_CGROUP_SCHED（模拟器 /proc/cgroups：
# PW3 一个子系统都没有，PW4 只有 memory），Android 的 set_sched_policy 退回 SCHED_BATCH，后台进程和前台在单核上平分 CPU：
# 后台同步、下载、刚切走的应用还在收尾，前台的滑动和翻页就跟着慢。
# 这里在宿主上补一个近似：zygote 生出来的应用进程里，oom_score_adj >= BG_NICE_ADJ（500 = 服务及以下：后台服务、
# 上一个应用、桌面不在前台时、缓存进程）的，所有线程 nice 设成 BG_NICE（10：CFS 权重 110 对 1024，约 1/10）；
# 回到前台 / 可见（adj 变小）时每个线程放回原来的 nice（记在 $W/bgnice/<pid>）。看门狗每 20 秒一次、前台一换就一次。
# 前台（0）、可见（100）、可感知（200，输入法）、备份（300）、重量级（400）不动。BG_NICE=0 关掉（并全部放回）。
# 锁：看门狗每 20 秒一次，cmd.sh 前台一换又起一个（后台子 shell，sleep 2 之后）。两个同时跑会互相覆盖 $W/bgnice/<pid> 的记录
# （一个记下的“原来的 nice”其实是另一个刚降的 10），放回时就回不到原值。mkdir 锁 + 持有者 pid；持有者没了算过期。
# 用 /proc/self/stat 拿真正的 pid：后台子 shell 里 $$ 还是父 shell 的。
# 读小文件不起进程（看门狗一轮里七成的外部命令是 $(cat 小文件)，走查 12-25）。每个用到的文件自己带一份定义：有的库会被单独引用。
# fis <文件> <值>：文件第一行等于这个值（代替 [ "$(cat f 2>/dev/null)" = v ]）；rd <变量> <文件>：第一行读进变量，读不了时变量为空并返回 1。
fis() { _fi=; [ -r "$1" ] && { read -r _fi < "$1"; } 2>/dev/null; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] || return 1; { read -r "$1" < "$2"; } 2>/dev/null; return 0; }
bgnice_lock() { # 最多等几秒（0 = 拿不到就算了）
    { read -r bl_me _ < /proc/self/stat; } 2>/dev/null || bl_me=$$
    bl_i=0; bl_s=0
    while ! mkdir $W/bgnice.lock 2>/dev/null; do
        rd bl_o "$W/bgnice.lock/pid"
        bl_stale=
        if [ -n "$bl_o" ]; then kill -0 "$bl_o" 2>/dev/null || bl_stale=1   # 持有者已经没了
        # 没写 pid（刚 mkdir 就被杀）：超过一分钟算过期
        elif [ -n "$(find $W/bgnice.lock -maxdepth 0 -mmin +1 2>/dev/null)" ]; then bl_stale=1; fi
        if [ -n "$bl_stale" ] && [ "$bl_s" -lt 3 ]; then bl_s=$((bl_s + 1)); rm -rf $W/bgnice.lock; continue; fi
        [ "$bl_i" -lt "${1:-0}" ] || return 1
        bl_i=$((bl_i + 1)); sleep 1
    done
    echo "$bl_me" > $W/bgnice.lock/pid
}
bgnice_unlock() { rm -rf $W/bgnice.lock; }
# 取 /proc/<pid>/stat 里 “) ” 之后的第 17 个字段（nice）和第 20 个字段（开始时间），不起 awk：bgn_f ${stat##*) }
bgn_f() { BGN_NICE=${17:-}; BGN_ST=${20:-}; }
bgnice_tick() {
    rd _vmp "$W/vdmemd.pid"
    [ -n "$_vmp" ] && kill -0 "$_vmp" 2>/dev/null && return 0
    [ -d "$W" ] || mkdir -p $W 2>/dev/null
    bgnice_lock 0 || return 0     # 另一个正在做：这一轮交给它
    bgnice_run; br_rc=$?
    bgnice_unlock
    return $br_rc
}
bgnice_run() {
    bn=${BG_NICE:-10}; ba=${BG_NICE_ADJ:-500}
    case "$bn" in ''|*[!0-9]*) bn=0 ;; esac
    case "$ba" in ''|*[!0-9]*) ba=500 ;; esac
    [ "$bn" -gt 19 ] && bn=19
    # 这个函数 Mini 上每轮都整套跑（Mini 默认不开 vdmemd）：走查 12-25 按函数的表里它占看门狗进程的 18%，每轮约 15 个外部命令
    # （四次 pidof、每个 zygote 一次 tr、每个应用进程一个 cat、每个线程一个 awk）。现在读文件用内建 read，zygote 的 pid 记下来复用。
    rd bset "$W/bgnice.val" || bset=
    case "$bset" in ''|*[!0-9]*) bset=${BG_NICE_SET:-10} ;; esac
    [ -d "$W/bgnice" ] || mkdir -p $W/bgnice 2>/dev/null || return 0
    # 记过的进程：没了就删记录；adj 变小了（或关掉了）就放回
    for f in $W/bgnice/*; do
        [ -f "$f" ] || continue
        bp=${f##*/}
        [ -d /proc/$bp ] || { rm -f "$f"; continue; }
        badj=; { read -r badj < /proc/$bp/oom_score_adj; } 2>/dev/null
        if [ "$bn" = 0 ] || [ -z "$badj" ] || [ "$badj" -lt "$ba" ] 2>/dev/null; then
            while read -r bt bo; do [ "$bo" = - ] && continue; [ -d /proc/$bp/task/$bt ] && renice "$bo" -p "$bt" >/dev/null 2>&1; done < "$f" 2>/dev/null
            # 降着的时候新开的线程继承了 BG_NICE，没有记录：仅在 bset != 10 时放回 0。
            # Android 后台线程池显式设 THREAD_PRIORITY_BACKGROUND（nice 10）：若 bset == 10 则无法区分，不误提至 0。
            if [ "$bset" != 10 ]; then
                for tt in /proc/$bp/task/[0-9]*; do
                    [ -f "$f" ] || break
                    bt=${tt##*/}; grep -q "^$bt " "$f" 2>/dev/null && continue
                    { read -r ts < $tt/stat; } 2>/dev/null || continue
                    bgn_f ${ts##*) }
                    [ "$BGN_NICE" = "$bset" ] && renice 0 -p "$bt" >/dev/null 2>&1
                done
            fi
            rm -f "$f"
        fi
    done
    [ "$bn" = 0 ] && return 0
    BG_NICE_SET=$bn
    echo "$bn" > $W/bgnice.val 2>/dev/null
    # zygote 的 pid 记在 $W/bgnice.zy（每项“pid:开始时间”）：进程还在、开始时间没变就直接用，不再每轮起四次 pidof 和 tr。
    # 每 30 次重新找一遍（万一后来多出一个 zygote）；记录对不上（zygote 重启过）也重新找。
    zy=; _bz_ok=1; BGN_ZN=$(( ${BGN_ZN:-0} + 1 ))
    rd _bz "$W/bgnice.zy" || _bz=
    [ -n "$_bz" ] && [ "$BGN_ZN" -lt 30 ] || _bz_ok=0
    if [ "$_bz_ok" = 1 ]; then
        for _be in $_bz; do
            zp=${_be%%:*}
            { read -r _bs < /proc/$zp/stat; } 2>/dev/null || { _bz_ok=0; break; }
            bgn_f ${_bs##*) }
            [ -n "$BGN_ST" ] && [ "$BGN_ST" = "${_be#*:}" ] || { _bz_ok=0; break; }
            zy="$zy $zp"
        done
    fi
    [ "$_bz_ok" = 1 ] && [ -n "$zy" ] || { zy=; BGN_ZN=0
    for zp in $(pidof zygote 2>/dev/null) $(pidof zygote64 2>/dev/null) $(pidof app_process32 2>/dev/null) $(pidof app_process 2>/dev/null); do
        zc=$(tr '\000' ' ' 2>/dev/null < /proc/$zp/cmdline) || continue
        case " $zc " in *" zygote "*|*" zygote64 "*|*" --zygote "*)
            case " $zy " in *" $zp "*) ;; *) zy="$zy $zp" ;; esac ;;
        esac
    done
    if [ -z "$zy" ]; then
        for zd in /proc/[0-9]*; do
            zc=$(tr '\000' ' ' 2>/dev/null < $zd/cmdline) || continue
            case " $zc " in *" zygote "*|*" zygote64 "*|*" --zygote "*) zy="$zy ${zd#/proc/}" ;; esac
        done
    fi
    _bz=
    for zp in $zy; do
        { read -r _bs < /proc/$zp/stat; } 2>/dev/null || continue
        bgn_f ${_bs##*) }; [ -n "$BGN_ST" ] && _bz="$_bz $zp:$BGN_ST"
    done
    echo "${_bz# }" > $W/bgnice.zy 2>/dev/null
    }
    [ -n "$zy" ] || return 0
    for d in /proc/[0-9]*; do
        bp=${d#/proc/}
        [ -f $W/bgnice/$bp ] && continue
        { read -r bs < $d/stat; } 2>/dev/null || continue
        bpp=${bs##*) }; bpp=${bpp#* }; bpp=${bpp%% *}     # 第 4 个字段 ppid（命令名里可能有空格，从 ") " 后面数）
        case " $zy " in *" $bpp "*) ;; *) continue ;; esac
        badj=; { read -r badj < $d/oom_score_adj; } 2>/dev/null
        [ -n "$badj" ] && [ "$badj" -ge "$ba" ] 2>/dev/null || continue
        : > $W/bgnice/$bp.tmp
        for tt in $d/task/[0-9]*; do
            bt=${tt##*/}
            { read -r ts < $tt/stat; } 2>/dev/null || continue
            bgn_f ${ts##*) }; bo=$BGN_NICE    # nice（stat 的第 19 个字段）
            case "$bo" in ''|*[!0-9-]*) continue ;; esac
            [ "$bo" -ge "$bn" ] 2>/dev/null && { echo "$bt -" >> $W/bgnice/$bp.tmp; continue; }     # 本来就更低（后台线程 THREAD_PRIORITY_BACKGROUND = 10）：记下，放回时不动
            renice "$bn" -p "$bt" >/dev/null 2>&1 && echo "$bt $bo" >> $W/bgnice/$bp.tmp
        done
        mv -f $W/bgnice/$bp.tmp $W/bgnice/$bp
    done
    return 0
}
# 停止 / 冻结前：全部放回（BG_NICE=0 的那一次 tick）
# 停止 / 冻结时一定要放回：等正在跑的那一轮最多 15 秒，等不到也照样放回（反正要停了）
bgnice_restore() {
    bgnice_lock 15 || t "bgnice: another run still holds the lock after 15 s, restoring anyway" 2>/dev/null
    BG_NICE=0 bgnice_run; rm -rf $W/bgnice $W/bgnice.val
    bgnice_unlock
}
