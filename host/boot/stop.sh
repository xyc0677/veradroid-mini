#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# 停止：先停宿主辅助进程，再 SIGKILL 容器 init（新 PID 命名空间的 1 号，一死内核杀掉整个命名空间），
# 卸载挂载，最后恢复 Kindle 界面。重复执行没关系。--stale：启动前清上次残留，不恢复 Kindle 界面。
VD=${VD:-$(cd "$(dirname "$0")/.." && pwd)}
cd / 2>/dev/null || true
# 调用方多半把我们的输出丢掉了（看门狗的“回 Kindle / 停止”：sh stop.sh >/dev/null 2>&1）：回 Kindle 这一段写了什么——
# 等了书库程序多久、有没有等到 load、哪一步超时——诊断包里就看不到（走查 12-23）。输出是 /dev/null 时改写到 /tmp 的停止日志
#（内存盘，不在系统盘上，不影响卸载；诊断包本来就带这个文件）。超过 256 KB 时先只留最后 64 KB。
_sl=/tmp/veradroid-mini-stop.log
if [ "$(readlink /proc/$$/fd/1 2>/dev/null)" = /dev/null ]; then
    [ "$( { wc -c < $_sl; } 2>/dev/null || echo 0)" -gt 262144 ] 2>/dev/null && { tail -c 65536 $_sl > $_sl.tmp 2>/dev/null && mv -f $_sl.tmp $_sl; }
    exec >>$_sl 2>&1
fi
. "$VD/boot/lib/common.sh"
type vx_mark >/dev/null 2>&1 && vx_mark   # 这次 stop 开始的时刻：退出清理按它认“退出过程中新点的启动”（exit_sweep，反馈 #437）
type tm_save >/dev/null 2>&1 && tm_save   # 耗时记录存到用户存储（重启 Kindle 后还在，S9）
rm -f $W/tm.pend $W/tm.work $W/tm.vis 2>/dev/null   # 没算完的打开计时不带进下一次（起点是上一个 Android 的）
for m in settings squashfs memory memkeep freeze framework container input network tester; do . "$VD/boot/lib/$m.sh"; done
[ -f "$VD/boot/lib/host_trim.sh" ] && . "$VD/boot/lib/host_trim.sh"
# VD_STOP_REASON：调用方说明为什么停（安装器等）。父进程常常已经退出，光看父进程看不出是谁停的（用户诊断）
[ "$1" = "--stale" ] || { test_on && tup > $W/test.stop0 2>/dev/null; }
[ "$1" = "--stale" ] || echo "[$(date +%H:%M:%S)] stop.sh called (parent $PPID: $(tr '\000' ' ' < /proc/$PPID/cmdline 2>/dev/null | cut -c1-120))${VD_STOP_REASON:+ reason: $VD_STOP_REASON}" >> $LOG
STALE=; [ "$1" = "--stale" ] && STALE=1
# 阅读时长（readstat.sh）：攒在 $W/rd.cur 里还没写出去的一段先记下来（完全退出 / 看门狗已被杀时也不丢）
[ -f "$VD/boot/lib/readstat.sh" ] && . "$VD/boot/lib/readstat.sh" && rd_flush 2>/dev/null
# --stale 的快速路径（社区报告：上一次退出得干干净净时，启动前这一段也要空转好几秒，单核上还和启动抢 CPU）。
# 判断一律从严，有一点拿不准就照旧走完整流程：
#  - $W 里只有完整停止以后本来就留着的东西（STALE_KEEP，下面的完整流程不碰它们）和这次启动自己的锁 starting；
#    pid 文件、显示通道 kfb、冻结组、模式标记……任何一个在都不算干净；
#  - 没有容器的挂载（$R、$SYS/ 下面；$SYS 本身是 common.sh 刚挂上的）、没有容器进程（unshare --in-ns、slirp4netns、
#    根目录在系统盘上的进程）；没有正在跑的完整 stop.sh。
# 干净时也不卸下系统盘：common.sh 刚挂上，卸下来 veradroid.sh 马上又要再挂一次（再跑一次 e2fsck）。
# 完整停止以后 $W 里还留着的（PW4 模拟器 0.8.13 实测）：常驻的自动更新 / 测试看守和它们的 pid、上次的日志和画面状态、
# 设置的副本。下面的完整流程不碰它们（input.log 除外：它只是删掉一个日志，触摸前端下次启动时重写）。
# STALE_KEEP / stale_clean 在 lib/container.sh：veradroid.sh 冷启动时就在自己进程里判断，干净时不再起本脚本（同完整版 perf/boot-path-x10）
# 上一轮为 USB 按住 volumd 的停止流程已经不在了（崩了 / 被杀）：标记作废，不能让它挡着以后唤醒 volumd
[ -f $W/usb.hold ] && ! usb_hold_active && { rm -f $W/usb.hold; killall -CONT volumd 2>/dev/null; }
if [ -n "$STALE" ] && stale_clean; then rm -f $W/stop.clean; t "stop --stale: nothing left from the previous run" >> $LOG 2>/dev/null; exit 0; fi
# 记下的清单只给紧接着的下一次 --stale 用一次：这次往后（启动到一半出错之类）留下的东西不能再靠它算干净
[ -n "$STALE" ] && rm -f $W/stop.clean
# 完整的 stop 和下一次启动不能叠在一起：负载高时 stop 可能跑很久，晚到的清理会删掉新一轮的 $W/fw、$W/kfb（kt5 模拟器实测）。
# veradroid.sh 启动前会等这个 pid 结束。放在 /tmp：$W 里的东西本脚本自己会删。
if [ -z "$STALE" ]; then echo $$ > /tmp/veradroid-mini-stop.pid; trap 'rm -f /tmp/veradroid-mini-stop.pid; stoplog_keep' EXIT; fi
# 启动还没做完就叫停（KT5 用户：点了启动 8 秒左右就退出）：以前这里不管还在跑的 veradroid.sh，它照样往下把 Android 起了
# （模拟器 kt5-5182：stop.sh 在第 8 秒、容器在第 26 秒起来），而本脚本同时在恢复 Kindle 界面——两边各做一半，回 Kindle 要十几分钟。
# 先结束那个 veradroid.sh（只结束本脚本开始之前就在启动的那个、而且不是本脚本的祖先：veradroid.sh 自己出错时也调本脚本），
# 再往下杀容器、恢复 Kindle 界面。它已经起来的子进程（显示桥、输入、容器……）下面照常按 pid 收拾；framework_stop 在后台
# 停服务的那一段由 framework_start 叫停。
if [ -z "$STALE" ]; then
    sp=$(cat $W/starting/pid 2>/dev/null)
    if [ -n "$sp" ] && kill -0 "$sp" 2>/dev/null && grep -q "boot/veradroid.sh" /proc/$sp/cmdline 2>/dev/null; then
        a=$$; anc=" $$ "
        while [ -n "$a" ] && [ "$a" -gt 1 ] 2>/dev/null; do a=$(awk '/^PPid:/ {print $2}' /proc/$a/status 2>/dev/null); anc="$anc$a "; done
        s0=$(awk '{print $22}' /proc/$$/stat 2>/dev/null); s1=$(awk '{print $22}' /proc/$sp/stat 2>/dev/null)
        case "$anc" in *" $sp "*) ;; *)
            if [ -n "$s0" ] && [ -n "$s1" ] && [ "$s1" -le "$s0" ] 2>/dev/null; then
                kill "$sp" 2>/dev/null
                i=0; while kill -0 "$sp" 2>/dev/null && [ $i -lt 20 ]; do usleep 100000; i=$((i + 1)); done
                kill -9 "$sp" 2>/dev/null
                rm -f $W/starting/pid; rmdir $W/starting 2>/dev/null
                t "stop: a start was still in progress (veradroid.sh pid $sp): ended it first" >> $LOG 2>/dev/null
            fi ;;
        esac
    fi
fi
# --shutdown：Kindle 正在关机 / 重启（bin/vdshutwatch 调用）。停 Android、卸载系统盘，但不要再把 Kindle 界面拉起来
SHUT=; [ "$1" = "--shutdown" ] && SHUT=1
# 关机时 /mnt/base-us 上的日志可能来不及落盘：每一步同时写进内核日志（串口 / dmesg 里能看到）
kmsg() { [ -n "$SHUT" ] && echo "veradroid-stop: $*" > /dev/kmsg 2>/dev/null; return 0; }
kmsg "begin"
RS=; [ -f $W/restarting ] && RS=1

_vmp=$(cat $W/vdmemd.pid 2>/dev/null)
if [ -n "$_vmp" ] && kill -0 "$_vmp" 2>/dev/null; then
    kill -TERM "$_vmp" 2>/dev/null
    _vi=0; while kill -0 "$_vmp" 2>/dev/null && [ $_vi -lt 10 ]; do usleep 100000; _vi=$((_vi + 1)); done
    kill -9 "$_vmp" 2>/dev/null
fi
rm -f $W/vdmemd.pid $W/vdmemd.log
_vpf=$(cat $W/vdprefetch.pid 2>/dev/null)
if [ -n "$_vpf" ] && kill -0 "$_vpf" 2>/dev/null; then
    kill -TERM "$_vpf" 2>/dev/null
    _vi=0; while kill -0 "$_vpf" 2>/dev/null && [ $_vi -lt 10 ]; do usleep 100000; _vi=$((_vi + 1)); done
    kill -9 "$_vpf" 2>/dev/null
fi
rm -f $W/vdprefetch.pid
_vdp=$(cat $W/vdd.pid 2>/dev/null)
if [ -n "$_vdp" ] && kill -0 "$_vdp" 2>/dev/null; then
    kill -TERM "$_vdp" 2>/dev/null
    _vi=0; while kill -0 "$_vdp" 2>/dev/null && [ $_vi -lt 10 ]; do usleep 100000; _vi=$((_vi + 1)); done
    kill -9 "$_vdp" 2>/dev/null
fi
rm -f $W/vdd.pid $W/vdd.log $W/vdd.status $X/ctl/vdd.cmd
[ -d $FZ ] && android_thaw 2>/dev/null          # 冻着的进程收不到 SIGKILL
type bg_thaw_all >/dev/null 2>&1 && bg_thaw_all 2>/dev/null
type net_resume >/dev/null 2>&1 && net_resume     # 冻结时停下的 slirp4netns（freeze.sh）：停着收不到 SIGTERM
# Collect full ancestor chain so saver_exit_check (grandchild of sleep_watch) never kills stop.sh itself.
anc=" $$ "
_ap=$$; _ai=0
while [ $_ai -lt 16 ]; do
    _ap=$(awk '$1=="PPid:"{print $2; exit}' /proc/$_ap/status 2>/dev/null)
    case "$_ap" in ''|0|1|*[!0-9]*) break ;; esac
    anc="$anc$_ap "
    _ai=$((_ai + 1))
done
in_anc() { case "$anc" in *" $1 "*) return 0 ;; esac; return 1; }
ps=
for f in guard watchdog sleep lipc usb usbfz cmd boot afterboot slirp shutw compile aot diagboot splash single_app.relaunch minipanel; do
    p=$(cat $W/$f.pid 2>/dev/null)
    [ -n "$p" ] || continue
    # 先杀非祖先子进程（watchdog 的 sleep 20 / sleep_watch 的 lipc-wait-event / after_boot 等）
    # 冻结期间的插电脑监听（usb.sh usb_fz_start）：本次停止就是它发起的（祖先）时它的子进程是本脚本和放开 volumd 的保底计时，不动
    # 不是祖先：先记下子进程（lipc-wait-event），父进程先结束，免得子进程一退它又去订阅
    case "$f" in usbfz) in_anc "$p" || { _fzc=$(pgrep -P "$p" 2>/dev/null); kill $p 2>/dev/null && ps="$ps $p"; for c in $_fzc; do kill $c 2>/dev/null && ps="$ps $c"; done; } ;; esac
    case "$f" in guard|watchdog|sleep|lipc|usb|boot|afterboot|compile|aot|diagboot|splash|single_app.relaunch|minipanel) for c in $(pgrep -P "$p" 2>/dev/null); do for cc in $(pgrep -P "$c" 2>/dev/null); do in_anc "$cc" && continue; kill $cc 2>/dev/null && ps="$ps $cc"; done; in_anc "$c" && continue; kill $c 2>/dev/null && ps="$ps $c"; done ;; esac
    in_anc "$p" && continue
    kill $p 2>/dev/null && ps="$ps $p"
done
for p in $(pgrep -f "lipc-wait-event .*com\.lab126\.hal usbPlugIn,usbPlugOut" 2>/dev/null); do kill $p 2>/dev/null && ps="$ps $p"; done
# 预编译的看守循环（compile_hold 起的，pid 在 compile.guard）也写 $LOG：一起停。工作进程看到 compile.quit 就不再开始新的等待
[ -d "$W" ] && : > $W/compile.quit 2>/dev/null
p=$(cat $W/compile.guard 2>/dev/null); [ -n "$p" ] && kill $p 2>/dev/null && ps="$ps $p"
for p in $(pgrep -f "^unshare -m -u -i -n -p -f -- sh .*--in-ns" 2>/dev/null); do
    for c in $(cat /proc/$p/task/$p/children 2>/dev/null) $p; do kill -9 $c 2>/dev/null && ps="$ps $c"; done
done
i=0
while [ -n "$ps" ] && [ $i -lt 10 ]; do
    a=; for p in $ps; do kill -0 $p 2>/dev/null && a=1; done
    [ -n "$a" ] || break
    usleep 100000; i=$((i + 1))
done
# 网络自愈（net_heal_kick，最长几分钟）：子 shell 连同它起的 timeout / chroot / toybox / nc 一起停。只杀子 shell 的话
# 它们还要活几十秒，根目录和 stdout（$LOG）都在系统盘上，storage_umount 等不到就把系统盘留着挂（GitHub #5）。
# 先 STOP 住它，免得杀子进程的时候它又起新的
p=$(cat $W/netheal.lock/pid 2>/dev/null); [ -n "$p" ] || p=$(cat $W/netheal.pid 2>/dev/null)
if [ -n "$p" ] && ! in_anc "$p" && kill -STOP "$p" 2>/dev/null; then
    for c in $(pgrep -P "$p" 2>/dev/null); do
        for cc in $(pgrep -P "$c" 2>/dev/null); do
            for c3 in $(pgrep -P "$cc" 2>/dev/null); do kill $c3 2>/dev/null && ps="$ps $c3"; done
            kill $cc 2>/dev/null && ps="$ps $cc"
        done
        kill $c 2>/dev/null && ps="$ps $c"
    done
    kill $p 2>/dev/null && ps="$ps $p"; kill -CONT "$p" 2>/dev/null
fi
for p in $ps; do kill -9 $p 2>/dev/null; done
kmsg "helpers and container killed"
for p in $(pgrep -f "^[^ ]*slirp4netns .*--api-socket $W/slirp.sock" 2>/dev/null); do kill $p 2>/dev/null; done
for f in guard watchdog sleep lipc usb usbfz cmd boot afterboot slirp shutw compile aot diagboot splash single_app.relaunch minipanel; do rm -f $W/$f.pid; done
# 锁屏编译时关掉的屏保（compile.sh compile_lock_begin）：停的时候改回原值；
# S26（#471 / #474）：即使 compile.pss 不在（被打断的编译 / 安装器残留），非 SSH 调试保活时也兜底检查并恢复为 0
if [ -f $W/compile.pss ]; then
    _pss_v=$(cat $W/compile.pss 2>/dev/null)
    case "$_pss_v" in 0|1) ;; *) _pss_v=0 ;; esac
    vd_timeout 3 lipc-set-prop -i com.lab126.powerd preventScreenSaver "$_pss_v" >/dev/null 2>&1 \
        || vd_timeout 3 lipc-set-prop com.lab126.powerd preventScreenSaver "$_pss_v" >/dev/null 2>&1 || true
    rm -f $W/compile.pss
elif [ -z "$SHUT" ] && [ -z "$RS" ] && [ ! -f "${UC_SSH_KEEPAWAKE:-/var/tmp/veradroid-mini-ssh/keep-awake}" ] && command -v lipc-get-prop >/dev/null 2>&1; then
    _pss_cur=$(vd_timeout 3 lipc-get-prop com.lab126.powerd preventScreenSaver 2>/dev/null | tr -dc '0-9')
    if [ -n "$_pss_cur" ] && [ "$_pss_cur" != 0 ]; then
        vd_timeout 3 lipc-set-prop -i com.lab126.powerd preventScreenSaver 0 >/dev/null 2>&1 \
            || vd_timeout 3 lipc-set-prop com.lab126.powerd preventScreenSaver 0 >/dev/null 2>&1 || true
        t "stop: cleared stale powerd preventScreenSaver=$_pss_cur -> 0 (no compile.pss)"
    fi
fi
rm -rf $W/appslim.lock $W/aot.out $W/compile.quit $W/compile.guard $W/compile.stale $W/compile.lock $W/compile.queue $W/compile.total $W/compile.index $W/kfb/ctl/compile.lockui $W/booted $W/pkglist.stamp $W/wifi.rx $W/wifi.busy $W/wifi.dl
[ -n "$STALE" ] || [ "${VD_KEEP_RETRY:-0}" = 1 ] || rm -f $W/boot.retry
croot=$(chroot_root)        # legacy：容器根的 设备号:inode，要在删 $W/pid、杀 init 之前记下来（之后就读不到了）
input_stop
display_stop
# 共用网络模式下传书开着时放行过的端口（cmd.sh fwd_on）：撤掉，不让 Kindle 的防火墙一直开着这个口
case "$(cat $W/fwd.id 2>/dev/null)" in ipt:*) iptables -D INPUT -i "$(cut -d: -f3 $W/fwd.id)" -p tcp --dport "$(cut -d: -f2 $W/fwd.id)" -j ACCEPT 2>/dev/null ;; esac
# saver_*：屏保期间被停掉时 sleep.sh 来不及删；残留的 saver_frozen 让下一次运行的看门狗一直当作在屏保（不预编译、不应用设置、蓝牙按键全丢；PW6 真机遇到）
[ -f $W/adbfwd.ipt ] && iptables -D INPUT -i "$(cut -d: -f2 $W/adbfwd.ipt)" -p tcp --dport "$(cut -d: -f1 $W/adbfwd.ipt)" -j ACCEPT 2>/dev/null   # 无线调试（webadmin.sh）
rm -f $W/adbfwd.ipt $W/adbfwd.id $W/adb.until $X/ctl/adb.on $SYS/data/misc/adb/adb_keys 2>/dev/null
rm -rf $W/wa.lock.* 2>/dev/null
[ -f $W/fwd.ipt ] && iptables -D INPUT -i "$(cut -d: -f2 $W/fwd.ipt)" -p tcp --dport "$(cut -d: -f1 $W/fwd.ipt)" -j ACCEPT 2>/dev/null
rm -f $W/netheal.pid $W/net.sig $W/net.last $W/net.fail $W/netheal.sig $W/netheal.again $W/resolv.new
rm -rf $W/netheal.lock $W/unusable.since $W/boot.boost
rm -f $W/fwd.id $W/fwd.ipt $W/fwd.port $W/epd.log $W/pid $W/unshare.pid $W/frozen $W/saver_frozen $W/saver_nofreeze $W/saver.idle $W/slirp.sock $W/slirp.log $W/resolv.conf $W/input.log $W/input.err $W/cmd.tok $W/cmd.caps $W/wd.cache $W/splash.on $W/splash.pid $W/weread.profile.aot.done $W/turbo.trimmed $W/single_app.started $W/single_app.restarts $W/single_app.restarts.tmp $W/single_app.relaunch.pid $W/single_app.seen $W/panel.am.pid $W/minipanel.pid $W/minipanel.touch $W/minipanel.out.* $W/fl.max $W/wm.max $W/warm.ok $W/weread.aot.sync.started $W/weread.aot.sync.retry
rm -rf $W/bgfz.lock $W/memfg.bg $W/memfg.bg.tmp* $W/memfg.frozen $W/memfg.frozen.tmp* $W/memfg.stopped $W/wifi.idle $W/wifi.psna $W/wifi.quiet $W/wifi.net $W/wifi.idleoff $W/exiting $W/exit.ack $W/sleep.cur $W/sleep.ev.* $W/lastinput $W/lasttouch $W/memfg.cur

# legacy（3.0 内核，只有挂载命名空间）：容器进程不会随 init 一起消失，按“根目录和容器 init 相同”逐个杀；
# 挂载在私有挂载命名空间里，随它一起消失；下面的卸载只是兜底
if [ "$(cat $W/mode 2>/dev/null)" = chroot ] || [ ! -e /proc/self/ns/pid ]; then
    i=0
    while [ $i -lt 20 ]; do
        cp=$(chroot_pids "$croot"); [ -n "$cp" ] || break
        kill -CONT $cp 2>/dev/null; kill -9 $cp 2>/dev/null
        usleep 200000; i=$((i + 1))
    done
    [ -n "$(chroot_pids "$croot")" ] && t "stop: container processes still alive: $(chroot_pids "$croot" | tr '\n' ' ')"
    awk -v r="$R/" 'index($2, r) == 1 { print length($2), $2 }' /proc/mounts | sort -rn | while read -r _ m; do
        umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null
    done
    rm -f $W/mode
fi
# Unmount per-file RO font bind-mounts under WeRead/Fonts cleanly before unmounting $R/$SYS
awk '/\/data\/media\/0\/WeRead\/Fonts\// { m=$2; gsub(/\\040/, " ", m); print length(m), m }' /proc/mounts 2>/dev/null | sort -rn | while read -r _ m; do
    umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null || true
done
for _wf in "$SYS/data/media/0/WeRead/Fonts"/*; do
    [ -f "$_wf" ] && [ ! -L "$_wf" ] && [ ! -s "$_wf" ] || continue
    awk -v p="$_wf" '{ m = $2; gsub(/\\040/, " ", m); if (m == p) { f = 1; exit } } END { exit !f }' /proc/mounts 2>/dev/null || rm -f "$_wf" 2>/dev/null || true
done
# Unmount all WeRead/app tmpfs telemetry/cache mounts cleanly before unmounting $R/$SYS so umount never hits EBUSY
awk -v base="$SYS/data/data/com.tencent.weread.eink/" '
    $3 == "tmpfs" && (index($2, base) == 1 || $2 ~ /\/files\/(xlog|tlog|bugly|beacon|mars)$/ || $2 ~ /\/com\.tencent\.weread\.eink\/code_cache$/) {
        print length($2), $2
    }' /proc/mounts | sort -rn | while read -r _ m; do
    umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null || true
done
type sqsh_umount >/dev/null 2>&1 && sqsh_umount
# 容器里的挂载随命名空间消失；外面只有 $R 自己的只读绑定
# Drop host-ns binds under $R/$SYS (binder_repair) before storage_umount
awk -v d="$SYS" 'index($2, d "/") == 1 {print length($2), $2}' /proc/mounts | sort -rn | while read _ m; do
    umount -l "$m" 2>/dev/null || true
done
_ri=0; while [ $_ri -lt 10 ] && grep -q " $R " /proc/mounts; do umount -l $R || break; _ri=$((_ri + 1)); done
# Kindle 书库的 bind（$R$KLIB_MP，2026-11-13 事故后从 data/media/0/KindleLibrary 挪到根下）：在私有挂载命名空间里，
# 上面卸完之后宿主表里不应该再有。万一还在（容器进程没杀干净、unshare -m 失败等），这里大声记下来并再卸一次：
# 留着它，以后对 $SYS 的任何 rm -rf 都可能穿过去删到 Kindle 的书。
if grep -q " $R$KLIB_MP " /proc/mounts; then
    t "!!! stop: Kindle library still bound at $R$KLIB_MP on the host, unmounting"
    umount "$R$KLIB_MP" 2>/dev/null || umount -l "$R$KLIB_MP" 2>/dev/null
fi
freezer_cleanup
kmsg "container mounts released"
# 多看在前台时换过的显示密度会存进 Android 的设置文件：容器已经没了，趁系统盘还挂着把它抹掉（appprof.sh；下次开机前还会再抹一次）
[ -f "$VD/boot/lib/appprof.sh" ] && . "$VD/boot/lib/appprof.sh" && appprof_density_scrub >> $LOG 2>&1
[ -n "$STALE" ] && { cpu_gov_tune_restore 2>/dev/null || true; cpu_gov_restore 2>/dev/null || true; loopdio_restore 2>/dev/null || true; lmk_kernel_restore 2>/dev/null || true; ksm_restore 2>/dev/null || true; swapfile_off 2>/dev/null || true; type host_amazon_resume >/dev/null 2>&1 && host_amazon_resume || true; rm -rf $W/kfb; vd_timeout 5 sync 2>/dev/null || true; storage_umount; stoplog_keep; exit 0; }
cpu_gov_tune_restore 2>/dev/null || true
# 冷启动时 cpu_gov_set performance：启动中途失败（找不到触摸屏、input_start 失败）直接调 stop.sh 时 freezer 组还没建，
# android_thaw 不跑、调速器一直停在 performance（2026-12-07 审计）。cpu_gov_restore 没有 cpu_gov.state 时什么都不做
cpu_gov_restore 2>/dev/null || true
readahead_restore 2>/dev/null || true
loopdio_restore 2>/dev/null || true
dedup_stop 2>/dev/null || true
swapfile_off 2>/dev/null || true
zram_restore
wifi_ps_restore
[ -z "$RS" ] && wifi_restore_iface
# 完整退出后 Wi-Fi 交还 Kindle：用户在面板里关过 Wi-Fi 的标记不能留到下一次（$W 在 /dev/shm，一直留到重启，
# 之后唤醒不恢复 Wi-Fi、回 Kindle 时也不清 disableInterfaces；2026-12-07 审计）
[ -z "$RS" ] && rm -f "$W/wifi.useroff"
rm -f $W/cmdline $W/power.fifo
if [ -n "$RS" ]; then
    rm -f $W/restarting
elif [ -z "$SHUT" ]; then
    type host_amazon_resume >/dev/null 2>&1 && host_amazon_resume || true
    framework_start
    if [ -r "$W/fb0.rotate.orig" ]; then
        _fb_orig=$(cat "$W/fb0.rotate.orig" 2>/dev/null | tr -dc '0-9')
        if [ -n "$_fb_orig" ] && [ -w /sys/class/graphics/fb0/rotate ]; then
            echo "$_fb_orig" > /sys/class/graphics/fb0/rotate 2>/dev/null || true
        fi
        rm -f "$W/fb0.rotate.orig"
    fi
else
    if [ -r "$W/fb0.rotate.orig" ]; then
        _fb_orig=$(cat "$W/fb0.rotate.orig" 2>/dev/null | tr -dc '0-9')
        if [ -n "$_fb_orig" ] && [ -w /sys/class/graphics/fb0/rotate ]; then
            echo "$_fb_orig" > /sys/class/graphics/fb0/rotate 2>/dev/null || true
        fi
        rm -f "$W/fb0.rotate.orig"
    fi
    type host_amazon_resume >/dev/null 2>&1 && host_amazon_resume || true
fi
rm -f $W/usb.switched
[ -n "$SHUT" ] && vdkaf_stop 2>/dev/null      # Kindle 在关机：顶替框架的 vdkaf（KINDLE_UI=stop）不用再留
rm -rf $W/kfb
if [ -n "$SHUT" ]; then   # 关机时连自动更新也停掉（它的锁目录和日志在 /mnt/base-us 上）
    ap=$(cat $W/autoupdate.pid 2>/dev/null)
    [ -n "$ap" ] && { for c in $(pgrep -P "$ap" 2>/dev/null); do kill $c 2>/dev/null; done; kill "$ap" 2>/dev/null; }
fi
if [ -n "$SHUT" ]; then
    # 关机时：任何还开着 $VD/boot 里脚本的 VeraDroid 进程（漏记 pid 的子 shell 等）都会让 /mnt/base-us 卸不掉。
    # 只杀命令行里带 $VD/boot/ 的进程（都是 VeraDroid 自己的），本脚本跑的是 tmpfs 副本，不会误杀自己。
    for d in /proc/[0-9]*; do
        pid=${d#/proc/}; [ "$pid" = "$$" ] && continue
        case "$(tr '\000' ' ' < $d/cmdline 2>/dev/null)" in *"$VD/boot/"*) kill "$pid" 2>/dev/null && kmsg "killed leftover $pid" ;; esac
    done
    usleep 300000 2>/dev/null || sleep 1
elif [ -z "$RS" ]; then
    # 正常退出：这一轮留下的、开着 $VD/boot 里脚本或 $LOG 的进程（退出流程自己后来派出的子 shell、sleep、lipc 调用……）
    # 不结束的话系统盘卸不掉，插 USB 时 volumd 卸不掉 /mnt/base-us，电脑上是打不开的盘（反馈 #437）。只留新点的启动：common.sh exit_sweep
    exit_sweep
fi
sys_holders_kill
kmsg "storage_umount"
# 系统盘卸掉以前留一份宿主日志（去掉文件名）：退出以后在 Kindle 里点“诊断报告 / 上传日志”、只在模拟器上验证过的机型“上传测试结果”时，
# 系统盘没挂，以前报告里只有一句“veradroid.log: 未找到”，反复安装、闪退这类问题查不下去（#745）
if [ -f $LOG ]; then
    sl_d=$VD/logs; test_on && sl_d=$TDIR
    mkdir -p $sl_d; tail -c 200000 $LOG | redact > $sl_d/veradroid-last.log.new && mv -f $sl_d/veradroid-last.log.new $sl_d/veradroid-last.log
fi
vd_timeout 5 sync 2>/dev/null || true
storage_umount
# 卸完系统盘 / loop 还在（反馈 #437：开着 $LOG 的残留子 shell 让 umount 一直 busy，插 USB 时 volumd 卸不掉 /mnt/base-us）：
# 找出谁还开着系统盘 / 程序目录里的文件，记进 last-stop.log，是我们的就结束，再卸一次
if storage_held; then
    kmsg "system image still held: looking for holders"
    exit_holders
    vd_timeout 5 sync 2>/dev/null || true
    storage_umount
    if storage_held; then
        # 还卸不掉（开着它的是不能杀的祖先之类）：延迟卸载，loop 设成用完自动释放（losetup -d 对还在用的 loop 只置 autoclear），
        # 等最后一个开着它的进程退出，系统盘和 loop 自己就放掉了，不用等到重启
        # 但系统盘上的交换文件还开着时不能这样做（#448/#450）：延迟卸载以后它只剩盘内的相对路径，谁也关不掉，loop 照样摘不掉，
        # 下次安装 / 启动报“无法挂载系统镜像”。先确认 Android 停了再关；还关不掉就让系统盘挂着（下次启动 / 安装能正常关掉它）
        if sys_swap_active && ! sys_swap_off_sure; then
            vx_log "stop: system image still held and the swap file on it is still on: leaving $SYS mounted (not detaching lazily)"
        else
            vx_log "stop: system image still held after the second try: mounts=$(awk -v d="$SYS" '$2 == d || index($2, d "/") == 1 { printf "%s,", $2 }' /proc/mounts | cut -c1-200) loops=$(img_loops | tr '\n' ' '): detaching lazily"
            umount -l "$SYS" 2>/dev/null
            for _l in $(img_loops); do losetup -d "$(loop_dev "$_l")" 2>/dev/null; done
        fi
    fi
fi
if [ -n "$SHUT" ]; then
    t "shutdown: android stopped, system image released ($(grep -c " $SYS " /proc/mounts) mounts left)"
    kmsg "done; mounts left under $SYS: $(awk -v d="$SYS" '$2 == d || index($2, d "/") == 1 {printf "%s ", $2}' /proc/mounts); loop: $(losetup -a 2>/dev/null | grep -c veradroid)"
    # 还有谁占着 /mnt/base-us（诊断用）
    for d in /proc/[0-9]*; do
        h=$(ls -l $d/cwd $d/fd 2>/dev/null | grep -c "/mnt/base-us")
        [ "$h" -gt 0 ] && kmsg "holder ${d#/proc/} $(tr '\000' ' ' < $d/cmdline 2>/dev/null | cut -c1-100)"
    done
fi
# 用户存储上我们自己的 loop（vfat 上的 system.sqsh 等）刚卸完挂载那一下可能还摘不掉：再试几次，留着的话 Kindle 卸不下 /mnt/base-us
type vd_userstore_loops_release >/dev/null 2>&1 && vd_userstore_loops_release
# 为 USB 大容量存储按住的 volumd（S24，framework.sh usb_hold_volumd）：系统盘卸完了才放开，Kindle 接着把用户存储交给电脑
[ -f $W/usb.hold ] && usb_hold_release "stop done, system image $(storage_held && echo STILL HELD || echo released)"
# 自检：回到 Kindle 以后不应该再有任何东西占着用户存储、volumd 不应该还停着（common.sh 的 userstore_check）
[ -z "$SHUT" ] && [ -z "$RS" ] && { userstore_check stop; test_after_stop "$uc_line"; }
[ -z "$SHUT" ] && [ -z "$RS" ] && [ -z "$STALE" ] && [ ! -f "$W/usb.hold" ] && base_old_notice
# 完整退出做完了：记下 $W 里还剩什么，下一次启动的 --stale 看到的只有这些就走快速路径（stale_clean）
[ -z "$SHUT" ] && [ -z "$RS" ] && [ -z "$STALE" ] && [ -d "$W" ] && { ls -A $W 2>/dev/null | grep -vx -e stop.clean -e stop.clean.tmp > $W/stop.clean.tmp && mv -f $W/stop.clean.tmp $W/stop.clean; } 2>/dev/null
echo stopped
