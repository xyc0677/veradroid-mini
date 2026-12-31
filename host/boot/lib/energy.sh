# SPDX-License-Identifier: GPL-3.0-or-later
# 电量统计：
#  - 容器启动时记下电量和时间（$W/bat.start），状态里给出“自 Android 启动以来每小时掉多少电”（batdrain，%/h）；
#    充电或电量回升时重新起算。少于 10 分钟或掉电不到 1 % 时不给（数字没意义）。
#  - $SYS/battery.log：最多每 10 分钟一行“时间 电量 是否充电 状态(run/frozen/saver)”，看门狗顺手写；
#    面板的“阅读与耗电统计”据此分读书 / 回到 Kindle / 休眠或屏保算耗电（bat_mirror）。超过 64 KB 截掉前一半。
# 读小文件不起进程（看门狗一轮里七成的外部命令是 $(cat 小文件)，走查 12-25）。每个用到的文件自己带一份定义：有的库会被单独引用。
# fis <文件> <值>：文件第一行等于这个值（代替 [ "$(cat f 2>/dev/null)" = v ]）；rd <变量> <文件>：第一行读进变量，读不了时变量为空并返回 1。
fis() { _fi=; [ -r "$1" ] && { read -r _fi < "$1"; } 2>/dev/null; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] || return 1; { read -r "$1" < "$2"; } 2>/dev/null; return 0; }
bat_level() {
    b=$(vd_timeout 5 lipc-get-prop com.lab126.powerd battLevel 2>/dev/null)
    case "$b" in ''|*[!0-9]*) b=$(cat /sys/class/power_supply/*/capacity 2>/dev/null | head -1) ;; esac
    echo "$b"
}
# 是否插着电。先看内核给的电池状态（一次内建 read，不起进程）：Charging / Full 算插着，Discharging 算没插；
# 状态读不到或是别的值（Not charging、Unknown：有的机型充满后这样报）才去问 Kindle 的电源服务。
# 以前每次都经系统总线问电源服务（timeout + lipc-get-prop 两个进程，还要唤醒 powerd 和 dbus）：屏幕静止时每 10 秒一次（2026-12-22 实测）。
bat_charging() {
    _bc_k=0
    for _bc_f in ${VD_PS_DIR:-/sys/class/power_supply}/*/status; do
        [ -r "$_bc_f" ] || continue
        _bc_s=; read -r _bc_s < "$_bc_f" 2>/dev/null
        case "$_bc_s" in Charging|Full) return 0 ;; Discharging) _bc_k=1 ;; *) _bc_k=2; break ;; esac
    done
    [ "$_bc_k" = 1 ] && return 1
    [ "$(vd_timeout 5 lipc-get-prop com.lab126.powerd isCharging 2>/dev/null)" = 1 ]
}
# 冻着（屏保、回到 Kindle）的这一段掉了多少电：冻结时记一笔，解冻后对比，结果写进日志（诊断包里就能看到每一段休眠的耗电）。
# 两头都没在充电、时长满 DRAIN_MIN_S（3600 秒）、掉了至少 DRAIN_MIN_PCT（4）个点、而且每小时超过 DRAIN_RATE10 / 10（3%）才算“偏快”：
# Mini 的面板还不显示宿主通知，这里只记日志，不提示。
# 6 条耗电反馈（#216 #312 #348 #363 #436 #545）都卡在“等用户上传诊断”。DRAIN_HINT=0 不提示（日志照记）。
# 挂起统计 -> "成功次数 失败次数"（读不到什么都不输出）。4.9 / 5.15 内核在 debugfs 里，新一些的内核在 /sys/power/suspend_stats/ 下
suspend_counts() {
    _sc_f=${VD_SUSPEND_STATS:-/sys/kernel/debug/suspend_stats}
    if [ -r "$_sc_f" ]; then
        awk '$1 == "success:" { s = $2 } $1 == "fail:" { f = $2 } END { if (s != "" && f != "") print s, f }' "$_sc_f" 2>/dev/null
    elif [ -r "${VD_SUSPEND_DIR:-/sys/power/suspend_stats}/success" ]; then
        _sc_s=; _sc_x=
        { read -r _sc_s < "${VD_SUSPEND_DIR:-/sys/power/suspend_stats}/success"; read -r _sc_x < "${VD_SUSPEND_DIR:-/sys/power/suspend_stats}/fail"; } 2>/dev/null
        case "$_sc_s$_sc_x" in ''|*[!0-9]*) ;; *) echo "$_sc_s $_sc_x" ;; esac
    fi
    return 0
}
drain_mark() {
    _dm_b=$(bat_level); case "$_dm_b" in ''|*[!0-9]*) rm -f $W/drain.mark; return 0 ;; esac
    _dm_c=0; bat_charging && _dm_c=1
    _dm_q=-; type bat_cc_now >/dev/null 2>&1 && { set -- $(bat_cc_now); case "$1" in ''|-|*[!0-9a-fA-F]*) ;; *) _dm_q=$(( 0x$1 >> 16 )) ;; esac; }
    # 第 5–7 列（#626 / #690 / #698：刚进休眠的头一个小时不省电，原因没找到）：挂起成功 / 失败次数、电量计最近一次校正的内容，
    # 解冻后和当时的相减 / 比较。读不到写 -
    _dm_s=-; _dm_f=-; set -- $(suspend_counts); case "$1$2" in ''|*[!0-9]*) ;; *) _dm_s=$1; _dm_f=$2 ;; esac
    _dm_o=-; type bat_cc_now >/dev/null 2>&1 && { set -- $(bat_cc_now); [ -n "$3" ] && _dm_o=$3; }
    echo "$(date +%s) $_dm_b $_dm_c $_dm_q $_dm_s $_dm_f $_dm_o" > $W/drain.mark 2>/dev/null
    return 0
}
drain_check() {
    [ -s $W/drain.mark ] || return 0
    set -- $(cat $W/drain.mark 2>/dev/null); rm -f $W/drain.mark
    _dc_t0=$1; _dc_b0=$2; _dc_c0=$3; _dc_q0=${4:--}; _dc_s0=${5:--}; _dc_f0=${6:--}; _dc_o0=${7:--}
    case "$_dc_t0$_dc_b0" in ''|*[!0-9]*) return 0 ;; esac
    _dc_now=$(date +%s); _dc_dur=$((_dc_now - _dc_t0))
    [ "$_dc_dur" -ge 1800 ] 2>/dev/null || return 0
    _dc_b1=$(bat_level); case "$_dc_b1" in ''|*[!0-9]*) return 0 ;; esac
    _dc_c1=0; bat_charging && _dc_c1=1
    _dc_drop=$((_dc_b0 - _dc_b1)); _dc_r10=0
    [ "$_dc_drop" -gt 0 ] && _dc_r10=$((_dc_drop * 36000 / _dc_dur))
    # 库仑计（bat_cc_now，4.9 / 5.15 内核）：冻结前后相减是这一段真实用掉的毫安时。解冻后内核那行日志最多晚 30 秒才更新，
    # 这里读到的可能还是休眠前的那一行（差值偏小）；电量记录里下一行的 cc= 是准的
    _dc_q=
    case "$_dc_q0" in ''|-|*[!0-9]*) ;; *)
        type bat_cc_now >/dev/null 2>&1 && { set -- $(bat_cc_now); case "$1" in ''|-|*[!0-9a-fA-F]*) ;; *)
            _dc_q1=$(( 0x$1 >> 16 )); _dc_q=", coulomb counter $_dc_q0 -> $_dc_q1 mAh ($(( (_dc_q0 - _dc_q1) * 3600 / _dc_dur )) mA average)" ;; esac; } ;;
    esac
    # 这一段里睡成几次、没睡成几次（挂起统计相减），各段挂起从几点到几点、是谁发起的（4.9 / 5.15 内核日志里的
    # “[进程号:进程名]PM: suspend entry / exit 日期 时间 UTC”，最多列最后 6 段）。kt6 的诊断里看到过：头一段睡满一小时被定时叫醒，
    # 再睡下去才真正省电——有了这一行，下一份诊断里能直接看到是哪一段在耗电
    _dc_x=
    case "$_dc_s0$_dc_f0" in ''|*[!0-9]*) ;; *)
        set -- $(suspend_counts)
        case "$1$2" in ''|*[!0-9]*) ;; *) _dc_x=", suspends ok +$(($1 - _dc_s0)) failed +$(($2 - _dc_f0))" ;; esac ;;
    esac
    _dc_u=$(date -u -d "@$_dc_t0" '+%Y-%m-%d %H:%M:%S' 2>/dev/null); case "$_dc_u" in 20[0-9][0-9]-*) ;; *) _dc_u= ;; esac
    _dc_p=$(${VD_DMESG:-dmesg} 2>/dev/null | awk -v t0="$_dc_u" '
        { i = index($0, "PM: suspend entry "); k = 18; if (i == 0) { i = index($0, "PM: suspend exit "); k = 17 }
          if (i == 0) next
          r = substr($0, i + k); split(r, a, " "); hm = substr(a[2], 1, 8)          # a[1] = 日期，a[2] = 时间
          if (t0 != "" && (a[1] " " hm) < t0) next
          if (k == 18) { n++; e[n] = hm; x[n] = "?"; w[n] = "?"
                         j = index($0, "]PM: suspend"); if (j > 1) { h = substr($0, 1, j - 1); m = 0; for (q = length(h); q > 0; q--) if (substr(h, q, 1) == "[") { m = q; break }
                                                                     if (m) { h = substr(h, m + 1); sub(/^[0-9]*:/, "", h); if (h != "") w[n] = h } } }
          else if (n > 0) x[n] = hm }
        END { if (n == 0) exit; o = ""; sep = ""; s = n > 6 ? n - 5 : 1; for (q = s; q <= n; q++) { o = o sep w[q] " " e[q] "-" x[q]; sep = ", " } printf "; %d suspend(s), UTC: %s", n, o }' 2>/dev/null)
    t "energy: frozen for ${_dc_dur}s, battery $_dc_b0 -> $_dc_b1 ($((_dc_r10 / 10)).$((_dc_r10 % 10)) %/h, charging $_dc_c0/$_dc_c1)$_dc_q$_dc_x$_dc_p"
    # 上面那个库仑计读数可能还是休眠前的（内核那行日志最多晚 30 秒才更新；12-26 看 #690 / #698 时就被它骗了，以为只用了 2 毫安时）：
    # 再等 40 秒读一次，补记一行。这期间电量计按开路电压校正过的话也说明：那样差值里含校正，不全是用掉的
    case "$_dc_q0" in ''|-|*[!0-9]*) ;; *)
        if type bat_cc_now >/dev/null 2>&1; then
            ( sleep "${DRAIN_RECHECK_S:-40}" 2>/dev/null
              set -- $(bat_cc_now); case "$1" in ''|-|*[!0-9a-fA-F]*) exit 0 ;; esac
              _dc_q2=$(( 0x$1 >> 16 )); _dc_n=
              [ -n "$3" ] && [ "$3" != "-" ] && [ "$3" != "$_dc_o0" ] && _dc_n=" (the gauge was recalibrated meanwhile: part of the difference is the correction)"
              t "energy: coulomb counter read again: $_dc_q0 -> $_dc_q2 mAh over the ${_dc_dur}s frozen, $(( (_dc_q0 - _dc_q2) * 3600 / _dc_dur )) mA average$_dc_n" ) </dev/null 3>&- &
        fi ;;
    esac
    [ "$_dc_c0" = 0 ] && [ "$_dc_c1" = 0 ] || return 0
    [ "$_dc_dur" -ge "${DRAIN_MIN_S:-3600}" ] && [ "$_dc_drop" -ge "${DRAIN_MIN_PCT:-4}" ] && [ "$_dc_r10" -ge "${DRAIN_RATE10:-30}" ] || return 0
    t "energy: that is faster than expected for a sleeping device"
    return 0
}
bat_baseline() { # 起算点：uptime 秒 电量
    b=$(bat_level); case "$b" in ''|*[!0-9]*) return 0 ;; esac
    echo "$(cut -d. -f1 /proc/uptime) $b" > $W/bat.start
}
bat_state() { if [ -f $W/saver_frozen ]; then echo saver; elif [ -f $W/frozen ]; then echo frozen; else echo run; fi; }
# 电量记录的副本给面板“阅读与耗电统计”读（容器里 /dev/kfb/battery.log，tmpfs）：按“读书 / 回到 Kindle / 休眠或屏保”
# 分开算每小时掉多少电（功能清单 R16，和完整版 R4 同一格式）。整份最多 64 KB，够看一周
bat_mirror() {
    [ -d $X ] || return 0
    tail -c 65536 $SYS/battery.log > $X/battery.log.tmp 2>/dev/null && chmod 644 $X/battery.log.tmp && mv -f $X/battery.log.tmp $X/battery.log
    rm -f $X/battery.log.tmp 2>/dev/null; return 0
}
# 电量记录每行末尾加两列（S18，#436“跳电”分不清是真耗电还是电量计校正）：awake=上一行以来处理器醒着的比例 %（/proc/stat 的 jiffies
# 不含休眠，除以墙钟时间 × 100 × 核数）、busy=醒着时忙的比例 %。桌面 / 面板只读前 4 列，多出的列不影响。读不到就不写。
bat_cpu_cols() {
    _bt=$(date +%s); set -- $(head -n 1 /proc/stat 2>/dev/null)
    [ "$1" = cpu ] || return 0
    _bn=$(grep -c '^cpu[0-9]' /proc/stat 2>/dev/null); [ "${_bn:-0}" -ge 1 ] || _bn=1
    _bc="$_bt $(( $2 + $3 + $4 + $5 + ${6:-0} + ${7:-0} + ${8:-0} + ${9:-0} )) $(( $5 + ${6:-0} ))"
    _bp=$(cat $W/bat.cpu 2>/dev/null); echo "$_bc" > $W/bat.cpu
    [ -n "$_bp" ] || return 0
    echo "$_bp $_bc $_bn" | awk '{ dw = $4 - $1; dt = $5 - $2; di = $6 - $3; if (dw <= 0 || dt <= 0) exit;
        a = dt * 100 / (dw * 100 * $7); if (a > 100) a = 100; printf " awake=%d busy=%d", a + 0.5, (dt - di) * 100 / dt + 0.5 }'
}
# 这 10 分钟里谁用了 CPU（前 4 名，各占一个核的百分之几），写在电量记录每行的末尾：top=system_server:8,vdmemd:4,…
# 真机诊断（PW3 512 MB，0.9.189）：阅读时 busy 常年 20–30%、一小时掉 8% 左右，但日志里看不出是谁在用——
# 以后掉电快的诊断包里直接有名字。做法：把所有进程的 utime + stime 记一份快照（$W/bat.who），下次和它相减、按进程名合计。
# 每 10 分钟一次 cat + awk，开销可以不计；进程名是内核的 comm（最多 15 个字符，空格换成 _）。
# 老 BusyBox 1.28 的 awk：拼接不能写成 x = x (…)，打不开输入文件会直接退出（所以用 cat 喂，不把文件名交给 awk）。
bat_cpu_who() {
    _bw_now=$(cut -d. -f1 /proc/uptime 2>/dev/null)
    case "$_bw_now" in ''|*[!0-9]*) return 0 ;; esac
    cat ${VD_PROC:-/proc}/stat ${VD_PROC:-/proc}/[0-9]*/stat 2>/dev/null | awk -v prev="$W/bat.who" -v now="$_bw_now" '
        BEGIN { t0 = 0; cpu0 = -1; cpu1 = -1
                while ((getline l < prev) > 0) { n = split(l, f, " "); if (n == 1) t0 = f[1] + 0; else if (n == 2 && f[1] == "cpu") cpu0 = f[2] + 0; else if (n == 3) old[f[1] " " f[2]] = f[3] + 0 }
                close(prev) }
        $1 == "cpu" { cpu1 = $2 + $3 + $4; next }                              # /proc/stat 第一行：所有进程合计的 user + nice + system
        { s = $0; i = index(s, "("); p = 0; k = s
          while ((q = index(k, ")")) > 0) { p = p + q; k = substr(k, q + 1) }   # 最后一个 ")"：进程名里可能有括号和空格
          if (i == 0 || p <= i) next
          comm = substr(s, i + 1, p - i - 1); gsub(/[ \t]/, "_", comm); if (comm == "") next
          n = split(substr(s, p + 2), f, " "); if (n < 13) next
          cur[$1 " " comm] = f[12] + f[13] }                                   # 去掉 pid 和进程名后的第 12、13 列：utime、stime（单位 1/100 秒）
        END {
            if (prev == "") exit      # 没给快照文件（门禁在老 BusyBox 上只解析、不带参数地试跑这段程序）：不往空文件名里写
            out = ""; sep = ""
            if (t0 > 0 && now > t0) {
                for (k in cur) { split(k, kk, " "); d = cur[k]; if (k in old) d = d - old[k]; if (d > 0) use[kk[2]] += d }
                for (r = 0; r < 4; r++) {
                    best = ""; bv = 0
                    for (c in use) if (use[c] > bv) { bv = use[c]; best = c }
                    if (best == "") break
                    pc = bv / (now - t0); if (pc < 0.5) break
                    out = out sep best ":" int(pc + 0.5); sep = ","; delete use[best]
                }
            }
            # exited=：这段时间里已经退出、上面数不到的进程一共用了多少（总账减去还活着的进程各自的差值）。
            # 真机和模拟器上 busy 都比 top= 几项加起来高一大截——可能是大量“起来干点事就退出”的短命进程，有了这个数才知道是不是
            ex = -1
            if (t0 > 0 && now > t0 && cpu0 >= 0 && cpu1 >= cpu0) {
                alive = 0
                for (k in cur) { d = cur[k]; if (k in old) d = d - old[k]; if (d > 0) alive += d }
                ex = (cpu1 - cpu0 - alive) / (now - t0)
            }
            print now > prev; if (cpu1 >= 0) print "cpu " cpu1 > prev; for (k in cur) print k " " cur[k] > prev; close(prev)
            if (out != "") printf " top=%s", out
            if (ex >= 0.5) printf " exited=%d", ex + 0.5
        }' 2>/dev/null
}
# 用加载器启动的程序（ld-linux-armhf.so.3 --library-path … 程序），内核里的名字都叫 ld-linux-armhf.，看不出是谁：12-28 两台真机上它常年占
# 4–8% 的 CPU（像是自带运行库的第三方蓝牙翻页器工具），诊断里查不到。只在这一行真出现这个名字时才看命令行，换成程序名（不写路径和参数）。
bat_ld_name() { # 改 $_bl_l
    _ln_n=
    for _ln_p in ${VD_PROC:-/proc}/[0-9]*; do
        _ln_c=; { read -r _ln_c < $_ln_p/comm; } 2>/dev/null
        case "$_ln_c" in ld-linux*) ;; *) continue ;; esac
        _ln_n=$(tr '\000' '\n' < $_ln_p/cmdline 2>/dev/null | {
            read -r _a; _run=
            while read -r _a; do
                case "$_a" in
                --library-path|--preload|--argv0|--inhibit-rpath|--audit) read -r _a; continue ;;
                -*|'') continue ;;
                esac
                _a=${_a##*/}
                # 解释器后面那个才是真正的脚本
                [ -z "$_run" ] && case "$_a" in python*|luajit*|lua|node|perl|busybox|sh|bash) _run=$_a; continue ;; esac
                echo "$_a"; exit 0
            done
            echo "$_run"
        } | tr -c 'A-Za-z0-9._\n-' _ | cut -c1-24)
        [ -n "$_ln_n" ] && break
    done
    [ -n "$_ln_n" ] || return 0
    _ln_r=${_bl_l#*ld-linux}; _bl_l="${_bl_l%%ld-linux*}$_ln_n:${_ln_r#*:}"
}
# 这 10 分钟里 CPU 有多少时间跑在最高频率上（hi=百分比），写在电量记录每行里：调频器（ondemand / interactive，我们调过阈值让它
# 升频更积极）是不是让 CPU 在“只是看书”的时候也常驻高频，光看 busy 看不出来。读内核的累计表 time_in_state（每行“频率 累计时间”），
# 和上次的快照（$W/bat.freq）相减。没有这张表（内核没开 cpufreq 统计）就不写这一列。多核只看 cpu0（Kindle 的几个核同频）。
bat_cpu_freq() {
    _bf=${VD_TIS:-/sys/devices/system/cpu/cpu0/cpufreq/stats/time_in_state}
    [ -r "$_bf" ] || return 0
    awk -v prev="$W/bat.freq" '
        BEGIN { if (prev == "") exit; while ((getline l < prev) > 0) { n = split(l, f, " "); if (n == 2) old[f[1]] = f[2] + 0 } close(prev) }
        NF == 2 { cur[$1] = $2 + 0; if ($1 + 0 > top) top = $1 + 0 }
        END {
            if (prev == "") exit
            tot = 0; hi = 0; have = 0
            for (k in cur) { if (k in old) { have = 1; d = cur[k] - old[k]; if (d < 0) d = 0; tot += d; if (k + 0 == top) hi += d } }
            for (k in cur) print k " " cur[k] > prev; close(prev)
            if (have && tot > 0) printf " hi=%d", hi * 100 / tot + 0.5
        }' "$_bf" 2>/dev/null
}
# 这一刻的背光档位和 Wi-Fi 开关（fl= / wf=），写在电量记录每行里：掉电快的机器里有 CPU 几乎不忙的（诊断统计：KO3 busy 只有 6、
# 每小时掉 10%），更像是背光或 Wi-Fi，不记下来分不清。读宿主自己发布的状态文件（$X/ctl/status，status_write 定时刷新），
# 不另外去问 Kindle。是写这一行时的瞬时值，不是 10 分钟的平均。
bat_env_cols() {
    [ -r "$X/ctl/status" ] || return 0
    awk -F= '$1 == "light" { l = $2 } $1 == "wifi" { w = $2 } END { o = ""; if (l != "") o = o " fl=" l; if (w != "") o = o " wf=" w; printf "%s", o }' "$X/ctl/status" 2>/dev/null
}
# 瞬时电流（毫安，放电多半是负数）：/sys/class/power_supply 下电池的 current_now。3.0 内核的单位是毫安，别的是微安，
# 按电压读数的大小认（同 bat_power_cols）。读不到不输出。只读两个文件，不碰电量计校正的记号。
bat_ma_now() {
    for _bn_p in ${VD_PSY:-/sys/class/power_supply}/*; do
        [ -r "$_bn_p/current_now" ] && [ -r "$_bn_p/voltage_now" ] || continue
        _bn_c=; _bn_v=
        read -r _bn_c < "$_bn_p/current_now" 2>/dev/null || true
        read -r _bn_v < "$_bn_p/voltage_now" 2>/dev/null || true
        case "$_bn_c" in ''|-|*[!0-9-]*|?*-*) continue ;; esac
        case "$_bn_v" in ''|*[!0-9]*) continue ;; esac
        if [ "$_bn_v" -gt 100000 ]; then echo $((_bn_c / 1000)); else echo "$_bn_c"; fi
        return 0
    done
    return 0
}
# 冻结后过一会儿（默认 40 秒：按了电源键到机器真正挂起一般要一分多钟，这时还醒着）量一次待机电流，记一行。
# #690 的诊断：同一台 PW5，在线更新之前这一刻约 4 毫安，更新之后约 67 毫安，挂起里也照样在耗（一小时九个点），
# 日志里却看不出是哪样东西没关。所以电流超过 STANDBY_HIGH_MA（默认 30）时把无线、无线省电、前光、负载一起记下；
# 无线省电这时还关着（别人关了没恢复：Kindle 自己一直开着）就把它打开，过 10 秒再量一次，结果也记下。
# 量三次取最小的（自己读文件这一下也算耗电）。中途解冻、挂起过、在充电都不记。由 freeze.sh 在后台调。
# 现在还冻着吗：退回 Kindle 冻结是 $W/frozen，息屏冻结是 $W/saver_frozen（走查 12-27：只认前一个，息屏后一行都不记，
# 而 #690 要查的正是息屏这一段；完整版默认退回 Kindle 是整个停掉，等于一次都不会记）。
standby_frozen() {
    [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ]
}
standby_sample() {
    _ss_d=${STANDBY_SAMPLE_S:-40}
    case "$_ss_d" in ''|0|*[!0-9]*) return 0 ;; esac
    _ss_u0=; { read -r _ss_u0 _ < "${VD_UPTIME:-/proc/uptime}"; } 2>/dev/null; _ss_u0=${_ss_u0%%.*}
    sleep "$_ss_d"
    standby_frozen || return 0
    _ss_u1=; { read -r _ss_u1 _ < "${VD_UPTIME:-/proc/uptime}"; } 2>/dev/null; _ss_u1=${_ss_u1%%.*}
    case "$_ss_u0$_ss_u1" in ''|*[!0-9]*) return 0 ;; esac
    [ $((_ss_u1 - _ss_u0)) -le $((_ss_d + 20)) ] || return 0
    bat_charging && return 0
    _ss_c0=$(standby_cpu_ticks); _ss_i0=$(standby_idle_snap)
    _ss_ma=$(standby_ma3); [ -n "$_ss_ma" ] || return 0
    if [ "$_ss_ma" -lt "${STANDBY_HIGH_MA:-30}" ]; then t "energy: standby current $_ss_ma mA ${_ss_d}s after freezing"; return 0; fi
    type wifi_ps_state >/dev/null 2>&1 || { [ -r "$VD/boot/lib/network.sh" ] && . "$VD/boot/lib/network.sh"; } 2>/dev/null
    _ss_ps=; type wifi_ps_state >/dev/null 2>&1 && _ss_ps=$(wifi_ps_state 2>/dev/null)
    _ss_w=
    for _ss_n in ${VD_NETSYS:-/sys/class/net}/wlan0 ${VD_NETSYS:-/sys/class/net}/mlan0; do
        [ -r "$_ss_n/operstate" ] || continue
        _ss_o=; read -r _ss_o < "$_ss_n/operstate" 2>/dev/null || true
        _ss_w="${_ss_n##*/}:${_ss_o:-?}"; break
    done
    _ss_l=
    for _ss_b in ${VD_BL:-/sys/class/backlight}/*; do
        [ -r "$_ss_b/actual_brightness" ] || continue
        _ss_v=; read -r _ss_v < "$_ss_b/actual_brightness" 2>/dev/null || true
        _ss_l="$_ss_l${_ss_l:+,}${_ss_b##*/}:${_ss_v:-?}"
    done
    _ss_la=; { read -r _ss_la _ < "${VD_LOADAVG:-/proc/loadavg}"; } 2>/dev/null
    # 量电流那几秒里 CPU 忙了百分之几：接近 0 而电流还高，就是哪样硬件没关；不低，就是有进程在空转
    _ss_cpu=$(echo "$_ss_c0 $(standby_cpu_ticks)" | awk 'NF == 4 { dt = $3 - $1; di = $4 - $2; if (dt > 0) printf "%d%%", (dt - di) * 100 / dt + 0.5 }')
    # 这几秒里第一个核在各个空闲档各待了多少毫秒：电流高而深的那几档（dpidle / mcdi 之类）一直是 0，就是芯片进不了低功耗
    # （有驱动占着时钟不放）；深档待得住而电流还高，就是芯片外面的东西（无线、屏、前光）在耗
    _ss_idle=$(printf '%s\n%s\n' "$_ss_i0" "$(standby_idle_snap)" | awk '
        NR == 1 { for (i = 1; i <= NF; i++) { split($i, a, "="); b[a[1]] = a[2] } }
        NR == 2 { o = ""; sep = ""; for (i = 1; i <= NF; i++) { split($i, a, "="); if (a[1] in b) { d = int((a[2] - b[a[1]]) / 1000); o = o sep a[1] ":" d; sep = "," } } printf "%s", o }')
    t "energy: standby current $_ss_ma mA ${_ss_d}s after freezing is high (wifi=${_ss_w:--} wifi_power_saving=${_ss_ps:-?} light=${_ss_l:--} load=${_ss_la:-?} cpu=${_ss_cpu:-?} idle_ms=${_ss_idle:-?})"
    if [ "$_ss_ps" = off ] && type wifi_ps_set >/dev/null 2>&1 && standby_frozen; then
        if wifi_ps_set on; then
            rm -f "$W/wifi.ps" 2>/dev/null
            sleep "${STANDBY_RECHECK_S:-10}"
            standby_frozen || return 0
            t "energy: Wi-Fi power saving was off while frozen: switched on, standby current now $(standby_ma3) mA"
        fi
    fi
    return 0
}
standby_cpu_ticks() { # /proc/stat 第一行 -> "全部 tick 空闲 tick"（空闲含等磁盘）；读不到不输出
    set -- $(head -n 1 "${VD_PROCSTAT:-/proc/stat}" 2>/dev/null)
    [ "$1" = cpu ] || return 0
    echo "$(( $2 + $3 + $4 + $5 + ${6:-0} + ${7:-0} + ${8:-0} + ${9:-0} )) $(( $5 + ${6:-0} ))"
}
standby_idle_snap() { # 第一个核各空闲档累计待的时间（微秒）-> 一行 "名字=微秒 名字=微秒 …"；没有 cpuidle 不输出
    _si_o=
    for _si_d in ${VD_CPUIDLE:-/sys/devices/system/cpu/cpu0/cpuidle}/state*; do
        [ -r "$_si_d/time" ] || continue
        _si_n=; _si_t=
        read -r _si_n _ < "$_si_d/name" 2>/dev/null || true
        read -r _si_t < "$_si_d/time" 2>/dev/null || true
        case "$_si_t" in ''|*[!0-9]*) continue ;; esac
        case "$_si_n" in ''|*[!A-Za-z0-9_.+-]*) _si_n=${_si_d##*/} ;; esac
        _si_o="$_si_o${_si_o:+ }$_si_n=$_si_t"
    done
    [ -n "$_si_o" ] && echo "$_si_o"
    return 0
}
standby_ma3() { # 两秒一次量三次，取放电最小的那次（毫安，正数）；读不到不输出
    _s3_m=
    for _s3_i in 1 2 3; do
        _s3_c=$(bat_ma_now); _s3_c=${_s3_c#-}
        case "$_s3_c" in ''|*[!0-9]*) ;; *) { [ -z "$_s3_m" ] || [ "$_s3_c" -lt "$_s3_m" ]; } && _s3_m=$_s3_c ;; esac
        [ "$_s3_i" = 3 ] || sleep "${STANDBY_GAP_S:-2}"
    done
    [ -n "$_s3_m" ] && echo "$_s3_m"
    return 0
}
# 电量记录每行再加三四列（调研第 58 轮；#626 “挂起 96% 还掉 10%”、#624 “阅读掉电快”都卡在分不清是真耗电还是电量计在跳）：
#   ma= 写这一行时的瞬时电流（毫安，负数是放电）、mv= 电池电压（毫伏）：/sys/class/power_supply 下电池的 current_now / voltage_now。
#       3.0 内核的节点单位是毫安 / 毫伏，别的是微安 / 微伏——按电压读数大小认（大于 100000 就是微单位），统一成毫单位。
#   cc= 库仑计（毫安时）：4.9 / 5.15 内核的电量计驱动每 30 秒往内核日志打一行 “… cc:0x2786604”，高 16 位是毫安时；没有这行
#       日志的机型用 charge_now。相邻两行相减就是这段时间真实用掉的电量，跨休眠的那一行直接给出休眠电流。
#   ocv=1 上一行以来电量计按开路电压校正过（内核日志里的 relaxed_ocv）：这一行的百分比变化里含校正，不能全算成耗电。
# 读不到的列不写。每 10 分钟一次：几次内建 read 加一趟 dmesg | awk。bat_cc_now 也给 drain_mark / drain_check 用。
bat_cc_now() { # -> "库仑计毫安时 那行日志的时间戳 最近一次校正的时间戳"，没有就是 -
    ${VD_DMESG:-dmesg} 2>/dev/null | awk '
        function ts(l,  i, j, t) { i = index(l, "["); j = index(l, "]"); if (i == 0 || j <= i) return "-"; t = substr(l, i + 1, j - i - 1); gsub(/ /, "", t); return t == "" ? "-" : t }
        { i = index($0, " cc:0x"); if (i == 0) i = index($0, ",cc:0x")
          if (i) { h = substr($0, i + 6); n = match(h, /[^0-9a-fA-F]/); if (n) h = substr(h, 1, n - 1); if (length(h) >= 5 && length(h) <= 8) { cc = h; cct = ts($0) } }
          i = index($0, "relaxed_ocv:")      # 校正那一行：记它的内容（开路电压 + 改写后的库仑计），不记时间——有的驱动每 10 秒打一行同样的
          if (i) { o = substr($0, i + 12); gsub(/[^0-9A-Za-z:,]/, "", o); c = index(o, "coulomb_cnt:"); v = o; sub(/,.*/, "", v); ot = v "" (c ? "/" substr(o, c + 12) : "") } }
        END { print (cc == "" ? "-" : cc), (cct == "" ? "-" : cct), (ot == "" ? "-" : ot) }'
}
bat_power_cols() {
    _pw_d=
    for _pw_p in ${VD_PSY:-/sys/class/power_supply}/*; do
        [ -r "$_pw_p/voltage_now" ] || continue
        _pw_t=; read -r _pw_t < "$_pw_p/type" 2>/dev/null || true
        [ "$_pw_t" = Battery ] && { _pw_d=$_pw_p; break; }
        case "$_pw_p" in *bat*) [ -n "$_pw_d" ] || _pw_d=$_pw_p ;; esac
    done
    _pw_v=; _pw_c=; _pw_q=; _pw_k=1; _pw_o=
    if [ -n "$_pw_d" ]; then
        read -r _pw_v < "$_pw_d/voltage_now" 2>/dev/null || true
        [ -r "$_pw_d/current_now" ] && { read -r _pw_c < "$_pw_d/current_now" 2>/dev/null || true; }
        [ -r "$_pw_d/charge_now" ] && { read -r _pw_q < "$_pw_d/charge_now" 2>/dev/null || true; }
    fi
    case "$_pw_v" in ''|*[!0-9]*) _pw_v= ;; *) [ "$_pw_v" -gt 100000 ] && _pw_k=1000 ;; esac
    case "$_pw_c" in ''|-|*[!0-9-]*|?*-*) _pw_c= ;; esac
    case "$_pw_q" in ''|*[!0-9]*) _pw_q= ;; esac
    [ -n "$_pw_c" ] && [ -n "$_pw_v" ] && _pw_o="$_pw_o ma=$((_pw_c / _pw_k))"
    [ -n "$_pw_v" ] && _pw_o="$_pw_o mv=$((_pw_v / _pw_k))"
    set -- $(bat_cc_now)
    _pw_cc=
    case "$1" in ''|-|*[!0-9a-fA-F]*) ;; *) _pw_cc=$(( 0x$1 >> 16 )) ;; esac
    [ -n "$_pw_cc" ] || { [ -n "$_pw_q" ] && [ -n "$_pw_v" ] && _pw_cc=$((_pw_q / _pw_k)); }
    [ -n "$_pw_cc" ] && _pw_o="$_pw_o cc=$_pw_cc"
    case "$3" in ''|-) ;; *)
        _pw_l=; [ -r $W/bat.ocv ] && { read -r _pw_l < $W/bat.ocv 2>/dev/null || true; }
        [ "$3" != "$_pw_l" ] && { [ -n "$_pw_l" ] && _pw_o="$_pw_o ocv=1"; echo "$3" > $W/bat.ocv 2>/dev/null; } ;;
    esac
    printf '%s' "$_pw_o"
}
bat_log() {
    [ -f $X/battery.log ] || bat_mirror
    now=$(cut -d. -f1 /proc/uptime)
    rd _bl_t "$W/bat.logt"; case "$_bl_t" in ''|*[!0-9]*) _bl_t=-9999 ;; esac
    [ $((now - _bl_t)) -ge 600 ] || return 0
    echo $now > $W/bat.logt
    b=$(bat_level); case "$b" in ''|*[!0-9]*) return 0 ;; esac
    c=0; bat_charging && c=1
    f=$SYS/battery.log
    [ "$( { wc -c < $f; } 2>/dev/null || echo 0)" -gt 98304 ] && { tail -c 49152 $f > $f.tmp 2>/dev/null && mv -f $f.tmp $f; }   # 每行多了 top=…，上限相应放大（仍然留住 48 小时以上）
    _bl_l="$(date +%s) $b $c $(bat_state)$(bat_cpu_cols)$(bat_env_cols)$(bat_power_cols)$(bat_cpu_freq)$(bat_cpu_who)"
    case "$_bl_l" in *ld-linux*) bat_ld_name ;; esac
    echo "$_bl_l" >> $f
    type kui_hot_note >/dev/null 2>&1 && kui_hot_note "$_bl_l"      # Kindle 框架死循环占着一个核（kuihot.sh）
    bat_mirror
    # 充电或者电量回升：起算点重设
    set -- $(cat $W/bat.start 2>/dev/null)
    if [ $c = 1 ] || [ -z "$2" ] || [ "$b" -gt "$2" ]; then bat_baseline; fi
}
# 诊断包里的电源探测（kindle-power-probe.txt，调研第 58 轮）：各代内核上“电流 / 库仑计、处理器空闲档、挂起统计”到底有哪些节点、
# 读数是什么，现在大半是按固件镜像推断的。只读，全部是 cat；中间隔 PP_SLEEP（5）秒采两次中断表，算出这几秒里谁在叫醒处理器。
# VD_SYSROOT 是给测试用的前缀（平时是空的）。
power_probe() {
    _pr=${VD_SYSROOT:-}
    echo "uptime=$(cut -d' ' -f1 $_pr/proc/uptime 2>/dev/null) kernel=$(uname -r 2>/dev/null)"
    echo "== power_supply"
    for _pf in $_pr/sys/class/power_supply/*/uevent; do [ -r "$_pf" ] || continue; echo "# $_pf"; cat "$_pf" 2>/dev/null; done
    echo "== cpuidle"
    for _pf in $_pr/sys/devices/system/cpu/cpu*/cpuidle/state*; do
        [ -d "$_pf" ] || continue
        echo "$_pf name=$(cat $_pf/name 2>/dev/null) desc=$(cat $_pf/desc 2>/dev/null) time_us=$(cat $_pf/time 2>/dev/null) usage=$(cat $_pf/usage 2>/dev/null) disable=$(cat $_pf/disable 2>/dev/null)"
    done
    echo "== cpufreq"
    for _pf in scaling_governor scaling_cur_freq scaling_min_freq scaling_max_freq; do
        [ -r $_pr/sys/devices/system/cpu/cpu0/cpufreq/$_pf ] && echo "$_pf=$(cat $_pr/sys/devices/system/cpu/cpu0/cpufreq/$_pf 2>/dev/null)"
    done
    [ -r $_pr/sys/devices/system/cpu/cpu0/cpufreq/stats/time_in_state ] && { echo "# time_in_state"; cat $_pr/sys/devices/system/cpu/cpu0/cpufreq/stats/time_in_state 2>/dev/null; }
    echo "online=$(cat $_pr/sys/devices/system/cpu/online 2>/dev/null)"
    echo "== suspend"
    for _pf in $_pr/sys/power/state $_pr/sys/power/autosleep $_pr/sys/power/pm_wakeup_irq $_pr/sys/power/mem_sleep; do [ -r "$_pf" ] && echo "$_pf=$(cat "$_pf" 2>/dev/null)"; done
    for _pf in $_pr/sys/power/suspend_stats/*; do [ -f "$_pf" ] && echo "$_pf=$(cat "$_pf" 2>/dev/null)"; done
    [ -r $_pr/sys/kernel/debug/suspend_stats ] && { echo "# debug/suspend_stats"; cat $_pr/sys/kernel/debug/suspend_stats 2>/dev/null; }
    echo "== interrupts over ${PP_SLEEP:-5} s (count, irq line)"
    _pt=${W:-/tmp}/pp.irq.$$
    cat $_pr/proc/interrupts > $_pt.a 2>/dev/null
    sleep ${PP_SLEEP:-5}
    cat $_pr/proc/interrupts > $_pt.b 2>/dev/null
    cat $_pt.a $_pt.b 2>/dev/null | awk '
        $1 ~ /:$/ { s = 0; for (i = 2; i <= NF; i++) { if ($i ~ /^[0-9]+$/) s += $i; else break }
                    n = ""; for (j = i; j <= NF; j++) n = n " " $j
                    if ($1 in a) { d = s - a[$1]; if (d > 0) printf "%d %s%s\n", d, $1, n } else a[$1] = s }' | sort -rn | head -n 15
    rm -f $_pt.a $_pt.b
    return 0
}
bat_status_lines() { # status_write 调用
    b=$(bat_level); set -- $(cat $W/bat.start 2>/dev/null)
    [ -n "$2" ] || return 0
    now=$(cut -d. -f1 /proc/uptime); el=$((now - $1))
    echo "batstart=$2"; echo "batmins=$((el / 60))"
    case "$b" in ''|*[!0-9]*) return 0 ;; esac
    if bat_charging || [ "$b" -gt "$2" ]; then bat_baseline; return 0; fi
    [ $el -ge 600 ] && [ $(($2 - b)) -ge 1 ] && awk -v d=$(($2 - b)) -v s=$el 'BEGIN { printf "batdrain=%.1f\n", d * 3600 / s }'
    return 0
}
