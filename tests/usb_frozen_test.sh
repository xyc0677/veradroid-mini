#!/bin/sh
# S24 / 反馈 #456（KPW4 5.10.2，Mini 0.4.93）：没有 MTP 的老固件上冻结回 Kindle 以后插电脑，volumd 约 1 秒后
# umount2("/mnt/base-us", MNT_DETACH) 把整个用户存储连同挂着的系统盘一起摘走，系统盘 / system.sqsh 的 loop 留在摘下来的树上，
# 以后每次启动都报“系统盘被占用”。
#  静态：do_exit 插着电脑时不冻结（usb_freeze_unsafe）、冻结后唤醒 volumd 前起监听（usb_fz_start）；framework_start / userstore_check
#        认 usb.hold；stop.sh 系统盘卸完才放开 volumd、杀监听时不杀发起者；usb_switch 按住 volumd；解冻前停监听；usb_watch 记 usbConfigured；
#        vd_swap_orphan 块摘“路径已不存在”的嵌套 sqsh loop（四份一字不差，swap_orphan_test 也核对）；sh -n
#  函数：usb_mtp（模拟器的 manual 占位 mtp.conf 不算 MTP）、usb_host_attached / usb_freeze_unsafe
#  监听脚本（假的 lipc-wait-event / killall，假的 stop）：
#   1 冻结时电脑枚举：先 STOP volumd、写 usb.hold，再停 Android；系统盘卸完才 CONT，监听退出
#   2 事件到时已经解冻：只 CONT volumd，不停 Android
#   3 晚了一步（/mnt/base-us 已被摘走）：杀掉冻着的进程、CONT volumd，不跑 stop
#   4 stop 一直不结束：最多按住 MAXS 秒就先 CONT volumd
#   5 lipc 失败、已经不冻结：监听退出
#  实跑（Linux root，有 losetup / mke2fs，S24_LIVE=1；在 Kindle 模拟器上跑）：外层盘延迟卸载后，里面文件上的嵌套 loop（system.sqsh）
#   只剩相对路径、外层 loop 摘不掉；vd_swap_orphan_off 摘掉嵌套 loop 以后外层 loop 摘得掉
# 用法：sh tests/usb_frozen_test.sh [要测的 sh]   全过返回 0
cd "$(dirname "$0")/.." || exit 2
SH=${1:-sh}
fails=0
ok() { echo "  ok   $*"; }
bad() { echo "  FAIL $*"; fails=$((fails + 1)); }
fn() { sed -n "/^$2() {/,/^}/p" "$1"; }
U=host/boot/lib/usb.sh; WD=host/boot/lib/watchdog.sh; F=host/boot/lib/framework.sh; S=host/boot/stop.sh; C=host/boot/lib/common.sh; V=host/boot/veradroid.sh

echo "== static"
de=$(fn $WD do_exit)
a=$(printf '%s\n' "$de" | grep -n 'usb_freeze_unsafe' | head -n 1 | cut -d: -f1)
b=$(printf '%s\n' "$de" | grep -n 'if android_freeze; then' | cut -d: -f1)
[ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] && ok "do_exit: computer attached -> stop before freezing" || bad "do_exit usb_freeze_unsafe ($a $b)"
printf '%s\n' "$de" | grep -q 'usb_hold_volumd "$de_me"' && ok "do_exit: volumd held while stopping" || bad "do_exit hold"
a=$(printf '%s\n' "$de" | grep -n 'usb_fz_start' | tail -n 1 | cut -d: -f1)
b=$(printf '%s\n' "$de" | grep -n '^ *framework_start$' | cut -d: -f1)
[ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] && ok "do_exit: frozen watch started before volumd wakes (framework_start)" || bad "do_exit usb_fz_start order ($a $b)"
fn $F framework_start | grep -q 'if usb_hold_active; then' && ok "framework_start keeps volumd stopped while held" || bad "framework_start"
fn $C userstore_check | grep -q 'usb_hold_active && continue' && ok "userstore_check leaves a held volumd alone" || bad "userstore_check"
r=$(grep -n 'usb_hold_release "stop done' $S | cut -d: -f1); u=$(grep -n '^storage_umount$' $S | tail -n 1 | cut -d: -f1); c=$(grep -n 'userstore_check stop' $S | cut -d: -f1)
[ -n "$r" ] && [ -n "$u" ] && [ -n "$c" ] && [ "$u" -lt "$r" ] && [ "$r" -lt "$c" ] && ok "stop.sh: volumd released after the system image, before the self check" || bad "stop.sh release order ($u $r $c)"
grep -q 'vd_userstore_loops_release >/dev/null 2>&1 && vd_userstore_loops_release' $S && ok "stop.sh retries our loops on the user store" || bad "stop.sh loops release"
grep -q 'for f in guard watchdog sleep lipc usb usbfz cmd' $S && ok "stop.sh knows usbfz.pid" || bad "stop.sh usbfz pid"
grep -q 'usbfz) in_anc "$p" ||' $S && ok "stop.sh does not kill the watch that started it" || bad "stop.sh usbfz ancestor"
grep -q '\[ -f $W/usb.hold \] && ! usb_hold_active && { rm -f $W/usb.hold' $S && ok "stop.sh drops a stale hold" || bad "stop.sh stale hold"
fn $U usb_switch | grep -q 'usb_hold_volumd' && fn $U usb_switch | grep -q 'if usb_mtp; then' && ok "usb_switch: usb_mtp, volumd held" || bad "usb_switch"
fn $U usb_watch | grep -q 'usbPlugIn,usbPlugOut,usbConfigured,usbUnconfigured' && ok "usb_watch subscribes usbConfigured" || bad "usb_watch events"
fn $U usb_watch_stop | grep -q 'usb_fz_stop' && ok "usb_watch_stop stops the frozen watch" || bad "usb_watch_stop"
grep -q 'type usb_fz_stop >/dev/null 2>&1 && usb_fz_stop' $V && grep -q 'usb_hold_active; then' $V && ok "thaw: refuses while stopping for USB, stops the watch first" || bad "veradroid.sh thaw"
for f in $C host/boot/repair/VeraDroid-Mini-Repair.sh installer/VeraDroid-Mini-Repair.sh installer/kual/extensions/VeraDroid-Mini/repair.sh; do
    grep -q 'case "$so_f" in /\*.sqsh|/\*.sqsh.new) \[ -e "$so_f" \] && continue' $f && ok "nested orphan loop in $f" || bad "nested orphan loop in $f"
done
for f in $U $WD $F $S $C $V; do $SH -n $f || bad "$f: $SH -n"; done
T=$(mktemp -d /tmp/s24t.XXXXXX) || exit 2
trap 'rm -rf "$T"' EXIT
$SH -c ". $U; usb_fz_script" > $T/usbfz.sh && $SH -n $T/usbfz.sh && ok "generated watch script: $SH -n" || bad "generated script"

echo "== functions"
mkdir -p $T/w $T/etc $T/udc/u0 $T/psy/ac
call() { # 设置... -- 命令
    $SH -c 'W=$1; shift; . '"$U"'; t() { :; }; initctl() { cat "$W/initctl.out" 2>/dev/null; }; eval "$*"' _ $T/w "$@"
}
call 'VD_TEST_UMS= VD_TEST_MTP=1 usb_mtp' && ok "VD_TEST_MTP" || bad "VD_TEST_MTP"
call 'VD_TEST_UMS=1 usb_mtp' && bad "VD_TEST_UMS" || ok "VD_TEST_UMS"
# usb_mtp 真读 /etc/upstart/mtp.conf：本机没有时就是大容量存储
[ -f /etc/upstart/mtp.conf ] || { call 'usb_mtp' && bad "no mtp.conf -> mass storage" || ok "no mtp.conf -> mass storage"; }
echo 'Unknown job: mtp' > $T/w/initctl.out
[ -f /etc/upstart/mtp.conf ] && { call 'usb_mtp' && bad "emulator stub mtp.conf (Unknown job) -> mass storage" || ok "emulator stub mtp.conf -> mass storage"; }
echo 'not attached' > $T/udc/u0/state; echo Mains > $T/psy/ac/type; echo 1 > $T/psy/ac/online
call 'VD_TEST_UDC='$T/udc' VD_TEST_PSY='$T/psy' usb_host_attached' && bad "charger, no usbConfigured: not a computer" || ok "charger: not a computer"
call 'VD_TEST_UDC='$T/udc' VD_TEST_PSY='$T/psy' VD_TEST_UMS=1 usb_freeze_unsafe' && bad "charger: freeze ok" || ok "charger: freeze ok"
: > $T/w/usb.host
call 'VD_TEST_UDC='$T/udc' VD_TEST_PSY='$T/psy' usb_host_attached' && ok "usbConfigured seen, cable in: computer" || bad "usb.host"
call 'VD_TEST_UDC='$T/udc' VD_TEST_PSY='$T/psy' VD_TEST_UMS=1 usb_freeze_unsafe' && ok "mass storage + computer: do not freeze" || bad "freeze_unsafe"
call 'VD_TEST_UDC='$T/udc' VD_TEST_PSY='$T/psy' VD_TEST_MTP=1 usb_freeze_unsafe' && bad "MTP + computer: freeze ok" || ok "MTP + computer: freeze ok"
echo 0 > $T/psy/ac/online
call 'VD_TEST_UDC='$T/udc' VD_TEST_PSY='$T/psy' usb_host_attached' && bad "usb.host but cable gone" || ok "usb.host but cable gone: not a computer"
rm -f $T/w/usb.host; echo configured > $T/udc/u0/state
call 'VD_TEST_UDC='$T/udc' VD_TEST_PSY='$T/psy' usb_host_attached' && ok "UDC configured: computer" || bad "UDC configured"

echo "== watch script"
# 假命令：lipc-wait-event 按 $T/ev.<n> 依次给事件（没有就失败）、killall / pgrep 记日志
mkdir -p $T/bin
cat > $T/bin/lipc-wait-event <<'EOF'
#!/bin/sh
n=$(cat $FT/evn 2>/dev/null || echo 0); n=$((n + 1)); echo $n > $FT/evn
[ -f $FT/ev.$n.pre ] && sh $FT/ev.$n.pre
# 真的 lipc-wait-event 只订一个事件时只打印参数（空行），订多个才打印事件名（kv-5136 模拟器实测）
for a in "$@"; do last=$a; done
case "$last" in *,*) ;; *) [ -f $FT/ev.$n ] && { echo; exit 0; } ;; esac
[ -f $FT/ev.$n ] && { cat $FT/ev.$n; exit 0; }
exit 1
EOF
cat > $T/bin/killall <<'EOF'
#!/bin/sh
echo "killall $*" >> $FT/act
EOF
printf '#!/bin/sh\nexit 1\n' > $T/bin/pgrep
printf '#!/bin/sh\n:\n' > $T/bin/sleep5   # 占位
chmod +x $T/bin/*
run_case() { # 名字：准备好 $T/c 以后跑监听，最多等 20 秒
    W=$T/c/w
    ( cd / && PATH=$T/bin:$PATH FT=$T/c USBFZ_KILLALL=$T/bin/killall STOPWAIT=${STOPWAIT:-} USBFZ_MOUNTS=$T/c/mounts USBFZ_SYSBLOCK=$T/c/sb exec $SH $T/usbfz.sh $W /vd /sys/vd sys.img ${MAXS:-150} ) </dev/null >/dev/null 2>&1 &
    rp=$!; i=0
    while kill -0 $rp 2>/dev/null && [ $i -lt 200 ]; do sleep 0.1 2>/dev/null || sleep 1; i=$((i + 1)); done
    kill -0 $rp 2>/dev/null && { kill $rp; bad "$1: watch did not exit"; return 1; }
    return 0
}
new_case() {
    rm -rf $T/c; mkdir -p $T/c/w $T/c/sb/loop0/loop
    : > $T/c/w/frozen
    printf '/dev/loop/0 /mnt/base-us vfat rw 0 0\n/dev/loopd0 /sys/vd ext4 rw 0 0\n' > $T/c/mounts
    echo /mnt/base-us/sys.img > $T/c/sb/loop0/loop/backing_file
    # 假 stop：记下当时的状态，然后“卸掉”系统盘
    cat > $T/c/w/usbfz-stop.sh <<EOF
#!/bin/sh
echo "stop hold=\$(cat $T/c/w/usb.hold 2>/dev/null) reason=\$VD_STOP_REASON vd=\$VD" >> $T/c/act
\${STOPWAIT:+sleep \$STOPWAIT}
grep -v ' /sys/vd ' $T/c/mounts > $T/c/m2; mv $T/c/m2 $T/c/mounts
: > $T/c/sb/loop0/loop/backing_file
echo "stop done" >> $T/c/act
EOF
}
echo "-- 1 computer while frozen"
new_case; echo usbConfigured > $T/c/ev.1
run_case c1
act=$(tr '\n' '|' < $T/c/act 2>/dev/null)
case "$act" in "killall -STOP volumd|stop hold="*" reason=usb-mass-storage vd=/vd|stop done|killall -CONT volumd|") ok "STOP, stop (held, reason), CONT in that order" ;; *) bad "order: $act" ;; esac
case "$act" in *"stop hold= "*|*"stop hold=reason"*) bad "usb.hold empty during stop" ;; *) ok "usb.hold set during stop" ;; esac
[ ! -f $T/c/w/usb.hold ] && ok "usb.hold removed" || bad "usb.hold left"
grep -q 'system image released' $T/c/w/usbfz.log && ok "logged: released" || { bad "log"; cat $T/c/w/usbfz.log; }
echo "-- 1b usbPlugOut first (charger unplugged), then a computer"
new_case; echo usbPlugOut > $T/c/ev.1; echo usbConfigured > $T/c/ev.2
run_case c1b
act=$(tr '\n' '|' < $T/c/act 2>/dev/null)
case "$act" in "killall -STOP volumd|stop hold="*"|stop done|killall -CONT volumd|") ok "usbPlugOut ignored, then STOP/stop/CONT" ;; *) bad "c1b: $act" ;; esac
echo "-- 2 thawed before the event arrived"
new_case; echo usbConfigured > $T/c/ev.1; echo "rm -f $T/c/w/frozen" > $T/c/ev.1.pre
run_case c2
act=$(tr '\n' '|' < $T/c/act 2>/dev/null)
[ "$act" = "killall -STOP volumd|killall -CONT volumd|" ] && ok "only STOP/CONT, android not stopped" || bad "c2: $act"
echo "-- 3 too late: /mnt/base-us already detached"
new_case; echo usbConfigured > $T/c/ev.1; printf '/dev/loopd0 /sys/vd ext4 rw 0 0\n' > $T/c/mounts
sleep 300 & vp=$!; echo $vp > $T/c/w/usbfz.pids
run_case c3
act=$(tr '\n' '|' < $T/c/act 2>/dev/null)
[ "$act" = "killall -STOP volumd|killall -CONT volumd|" ] && ok "no stop, volumd resumed" || bad "c3: $act"
kill -0 $vp 2>/dev/null && { bad "frozen process not killed"; kill $vp; } || ok "frozen processes killed"
grep -q 'too late' $T/c/w/usbfz.log && ok "logged: too late" || bad "c3 log"
echo "-- 4 stop never finishes: volumd resumed after MAXS"
new_case; echo usbConfigured > $T/c/ev.1
MAXS=1 STOPWAIT=4 run_case c4
act=$(tr '\n' '|' < $T/c/act 2>/dev/null)
case "$act" in "killall -STOP volumd|stop hold="*"|killall -CONT volumd|stop done|") ok "CONT while stop still running" ;; *) bad "c4: $act" ;; esac
grep -q 'volumd resumed anyway' $T/c/w/usbfz.log && ok "logged: resumed anyway" || bad "c4 log"
echo "-- 5 lipc fails and android is no longer frozen"
new_case; echo "rm -f $T/c/w/frozen" > $T/c/ev.1.pre
run_case c5
[ ! -s $T/c/act ] && ok "exits quietly" || bad "c5: $(cat $T/c/act)"

echo "== live"
if [ "${S24_LIVE:-0}" != 1 ] || [ "$(id -u)" != 0 ] || [ "$(uname -s)" != Linux ] || ! command -v mke2fs >/dev/null 2>&1; then
    echo "  skip (S24_LIVE=1, Linux root with mke2fs / losetup)"
else
    L=$(mktemp -d /tmp/s24l.XXXXXX) && L=$(cd "$L" && pwd -P)
    lp() { for b in /sys/block/loop*/loop/backing_file; do case "$(cat "$b" 2>/dev/null)" in *s24live-sys.img|*/system.sqsh) echo "${b%/loop/backing_file}" ;; esac; done; }
    dv() { x=${1##*/}; [ -b /dev/$x ] && echo /dev/$x || echo /dev/loop/${x#loop}; }
    dd if=/dev/zero of=$L/s24live-sys.img bs=1024 count=8192 2>/dev/null; mke2fs -q -F $L/s24live-sys.img >/dev/null 2>&1
    mkdir -p $L/sys $L/in
    if mount -o loop $L/s24live-sys.img $L/sys; then
        dd if=/dev/zero of=$L/sys/system.sqsh bs=1024 count=2048 2>/dev/null; mke2fs -q -F $L/sys/system.sqsh >/dev/null 2>&1
        mount -o loop,ro $L/sys/system.sqsh $L/in && umount $L/in   # 挂一下再卸：留下一个挂着 sqsh 的 loop（同 loopd1）
        ND=$(losetup -f 2>/dev/null); [ -n "$ND" ] && losetup "$ND" $L/sys/system.sqsh 2>/dev/null
        umount -l $L/sys
        nb=; for d in $(lp); do case "$(cat $d/loop/backing_file)" in /system.sqsh) nb=$d ;; esac; done
        [ -n "$nb" ] && ok "precondition: nested loop shows /system.sqsh" || ok "precondition: nested loop backing $(for d in $(lp); do cat $d/loop/backing_file; done | tr '\n' ' ')"
        sed -n '/^# BEGIN vd_swap_orphan/,/^# END vd_swap_orphan/p' $C > $L/blk.sh
        $SH -c ". $L/blk.sh; lg() { echo \"\$*\" >> $L/log; }; vd_swap_orphan_off s24live-sys.img lg" && ok "vd_swap_orphan_off returns 0" || bad "returned non-zero"
        grep -q 'detached nested loop' $L/log && ok "logged: nested loop detached" || { bad "nested log"; cat $L/log 2>/dev/null; }
        for d in $(lp); do losetup -d $(dv $d) 2>/dev/null; done
        sleep 1
        [ -z "$(lp)" ] && ok "outer loop released after the nested one" || bad "loops left: $(for d in $(lp); do echo "$d=$(cat $d/loop/backing_file)"; done)"
    else bad "live: mount failed"; fi
    for d in $(lp); do losetup -d $(dv $d) 2>/dev/null; done
    rm -rf $L
fi

[ $fails = 0 ] && { echo "ALL OK"; exit 0; }
echo "$fails FAILED"; exit 1
