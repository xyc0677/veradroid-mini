# SPDX-License-Identifier: GPL-3.0-or-later
# Android 在前台时，留在内存里的 Kindle Java 框架（cvm）太忙 / 没压下去怎么办。四套宿主程序共用同一份。
#
# 1. kui_hot_note / kui_hot_stop：cvm 死循环时把它停掉。
#    真机诊断（G001PX…，1 GB 双核，12-22 到 12-24）：Kindle 框架里有个线程死循环，cvm 连续两天多占满一整个核（电量记录里
#    cvm:93–100），退出再进 Android 几次都还在，直到 Kindle 重启才好。那几天应用只剩一个核能用，电也一直在掉。
#    电量记录每 10 分钟写一行，里面有各进程的 CPU 占用；连着 KUI_HOT_N（2）行 cvm 都占了醒着时间的 KUI_HOT_PCT（60）% 以上，
#    就转成 KINDLE_UI=stop 的样子：框架停掉、vdkaf 顶上（电源键靠它），回 Kindle 时冷启动一个新的框架。一次启动只做一次。
# 2. kui_park_again：第一遍挤压没压下去时补压。
#    cvm 正忙着的时候（刚从 Kindle 切过来，它在重扫书库）压不到 16 MB，只能停在 64 / 128 MB（诊断包里 103 次有 24 次大于 40 MB；
#    Oasis 2 有一次留了 118 MB，之后十分钟微信读书每分钟换页十几万次）。等它闲下来再压，最多等 KUI_AGAIN_N 轮。

kui_hot_note() { # 电量记录这一行里的 “… awake=99 … top=cvm:93,…”
    [ "${KUI_HOT:-1}" != 0 ] && [ -f $W/fw/paused ] && [ ! -f $W/fw/hot.done ] || return 0
    case "$1" in *" run"*) ;; *) return 0 ;; esac
    _kh_c=0; case "$1" in *[=,]cvm:*) _kh_c=${1##*[=,]cvm:}; _kh_c=${_kh_c%%[!0-9]*} ;; esac
    _kh_a=100; case "$1" in *awake=*) _kh_a=${1#*awake=}; _kh_a=${_kh_a%%[!0-9]*} ;; esac
    # 醒着不到两成的那一行说明不了什么（1% 里占 1%）：不算忙，也不清零
    [ "${_kh_a:-0}" -ge 20 ] 2>/dev/null || return 0
    if [ $(( ${_kh_c:-0} * 100 / _kh_a )) -lt "${KUI_HOT_PCT:-60}" ]; then rm -f $W/fw/hot.n; return 0; fi
    _kh_n=0; [ -r $W/fw/hot.n ] && { read -r _kh_n < $W/fw/hot.n; } 2>/dev/null
    case "$_kh_n" in ''|*[!0-9]*) _kh_n=0 ;; esac
    _kh_n=$((_kh_n + 1)); echo $_kh_n > $W/fw/hot.n
    [ "$_kh_n" -ge "${KUI_HOT_N:-2}" ] || return 0
    : > $W/fw/hot.done
    # 监视循环里没有 lib/framework.sh：另起一个进程做，要几秒到十几秒
    ( cd / && exec sh "$VD/boot/framework.sh" hot ) </dev/null >>"$LOG" 2>&1 &
}

kui_hot_stop() {
    framework_paused && [ -f $FWD/stopdone ] || return 0
    [ ! -f $W/frozen ] && [ ! -f $W/saver_frozen ] && [ ! -f $W/restarting ] || { rm -f $FWD/hot.done; return 0; }
    _ks_m=; [ -r $FWD/mode ] && read -r _ks_m < $FWD/mode
    case "$_ks_m" in keep|freeze|park) ;; *) return 0 ;; esac
    if [ ! -f "${KUI_FW_CONF:-/etc/upstart/framework.conf}" ] || [ ! -x "$(vdkaf_bin)" ] || [ "$(cat $SYS/vdkaf.bad 2>/dev/null)" = "$(vdkaf_id)" ]; then
        t "fw: the Kindle framework has been busy for over 20 minutes, but it cannot be stopped safely on this firmware: left alone"; return 0
    fi
    t "fw: the Kindle framework (cvm) kept a core busy for over 20 minutes: stopping it, a fresh one starts on the way back to Kindle"
    # 正好这时候回 Kindle：framework_start 看到 stopdone 不在就写 abort、等我们收尾（和进来时后台停服务是同一套）
    # 方式先记成 stop：做到一半被打断，回去时也会把框架起回来（起一个已经在跑的任务没有副作用）
    rm -f $FWD/stopdone $FWD/abort; echo $$ > $FWD/stopper
    echo stop > $FWD/mode
    grep -qx framework $FWD/stopped 2>/dev/null || echo framework >> $FWD/stopped
    kui_unpark
    if pidof KPPMainApp >/dev/null 2>&1; then
        grep -qx kppmainapp $FWD/stopped 2>/dev/null || echo kppmainapp >> $FWD/stopped
        _fw_tmo 15 stop kppmainapp >/dev/null 2>&1 &
        fw_unfreeze
        # 书库程序的窗口一没，X 把整个屏幕刷成白的（PW4 模拟器截到过）：它一退出就把 Android 的画面贴回去
        _ks_i=0; while pidof KPPMainApp >/dev/null 2>&1 && [ $_ks_i -lt 75 ]; do usleep 200000 2>/dev/null || sleep 1; _ks_i=$((_ks_i + 1)); done
        kui_hot_repaint REDRAW
        wait $!
    fi
    [ -f $FWD/abort ] || _fw_tmo 20 stop framework >/dev/null 2>&1
    _ks_i=0; while pidof cvm >/dev/null 2>&1 && [ $_ks_i -lt 40 ] && [ ! -f $FWD/abort ]; do usleep 250000 2>/dev/null || sleep 1; _ks_i=$((_ks_i + 1)); done
    if [ ! -f $FWD/abort ]; then
        fw_clear_restart_counters
        fw_fm_reap
        vdkaf_start
        _ks_i=0; _ks_ok=
        while [ $_ks_i -lt 12 ] && [ ! -f $FWD/abort ]; do
            [ "$(_fw_tmo 3 lipc-get-prop com.lab126.kaf frameworkStarted 2>/dev/null)" = 1 ] && { _ks_ok=1; break; }
            sleep 1; _ks_i=$((_ks_i + 1))
        done
        if [ -n "$_ks_ok" ]; then t "fw: the busy framework is gone, power key handled by vdkaf"
        elif [ ! -f $FWD/abort ]; then
            t "fw: vdkaf is not answering on com.lab126.kaf: starting the framework again"
            vdkaf_stop; echo stopfail > $FWD/mode; vdkaf_id > $SYS/vdkaf.bad 2>/dev/null
            _fw_tmo 15 start framework >/dev/null 2>&1
        fi
    fi
    kui_hot_repaint FULL
    touch $FWD/stopdone
    return 0
}
# 指标服务 fastmetrics 跟着框架一起停：upstart 盯的是外面那层 shell，里面的进程有时收了 TERM 还卡着不走。留着它很糟：
# powerd 每次切换状态都同步给它报数，它不答就等到超时——PW4 模拟器上按电源键 32 秒才进屏保，结束它以后 0.3 秒。
# 只在任务已经是停着的时候清（在跑的绝不能碰）。
fw_fm_reap() {
    _fr_i=0
    while [ $_fr_i -lt 6 ]; do
        _fr_p=$(pidof fastmetrics 2>/dev/null); [ -n "$_fr_p" ] || return 0
        case "$(_fw_tmo 3 initctl status fastmetrics 2>/dev/null)" in *stop/waiting*) ;; *) usleep 500000 2>/dev/null || sleep 1; _fr_i=$((_fr_i + 1)); continue ;; esac
        [ $_fr_i -ge 2 ] && { kill -9 $_fr_p 2>/dev/null; t "fw: leftover fastmetrics ($_fr_p) ended: the power key would wait for it"; return 0; }
        usleep 500000 2>/dev/null || sleep 1; _fr_i=$((_fr_i + 1))
    done
    return 0
}
kui_hot_repaint() { # REDRAW 只补差异 / FULL 整屏刷。正在回 Kindle 时不画
    [ ! -f $FWD/abort ] && [ ! -f $W/frozen ] && type epd_send >/dev/null 2>&1 && epd_send "$1" >/dev/null 2>&1
    return 0
}

kui_cvm_ticks() { # cvm 用掉的 CPU（1/100 秒），没有就是空
    for _kt_p in $(pidof cvm 2>/dev/null); do
        _kt_s=; { read -r _kt_s < "${VD_PROC:-/proc}/$_kt_p/stat"; } 2>/dev/null || continue
        set -- ${_kt_s##*) }; echo $(( ${12:-0} + ${13:-0} )); return 0
    done
}
kui_park_again() { # 在 framework_stop 的后台那一段里，第一遍挤压之后
    _ka_id="$$.$(cut -d' ' -f1 /proc/uptime 2>/dev/null)"; echo "$_ka_id" > $FWD/again
    _ka_i=0
    while [ $_ka_i -lt "${KUI_AGAIN_N:-10}" ]; do
        _ka_i=$((_ka_i + 1))
        [ "$(kui_kb "$KUI_CG/memory.usage_in_bytes")" -gt "${KUI_AGAIN_KB:-40960}" ] 2>/dev/null || return 0
        _ka_a=$(kui_cvm_ticks); sleep "${KUI_AGAIN_S:-30}"
        # 回过 Kindle（abort / parked 没了）或者又进来一次（again 换了人）：不归这一段管了
        [ -s $FWD/parked ] && [ ! -f $FWD/abort ] && [ "$(cat $FWD/again 2>/dev/null)" = "$_ka_id" ] || return 0
        _ka_b=$(kui_cvm_ticks)
        [ -n "$_ka_a" ] && [ -n "$_ka_b" ] || return 0
        # 每秒用 5 个滴答（5%）以上还算忙：这时候压下去马上又换回来
        [ $((_ka_b - _ka_a)) -le $(( ${KUI_AGAIN_S:-30} * 5 )) ] || continue
        kui_park_squeeze
    done
    return 0
}
