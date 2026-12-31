#!/bin/sh
# 反馈 #437（KPW5 5.19.2）：回 Kindle 后插 USB 进不了传输模式，只能强制重启。stop.sh 的正常退出清理只结束“stop.sh 开始之前就在”的
# 进程，退出流程自己后来派出的子 shell 被放过，一直开着 $VD/boot 里的脚本和系统盘上的 $LOG，系统盘 / loop 卸不掉。
#  1 静态（另：命令监听 do_exit 前把自己开着的 $LOG 挪开；二次卸载仍失败就延迟卸载、loop 置 autoclear）：common.sh 里的退出清理（exit_sweep / exit_holders …）一字不差；stop.sh 一开始 vx_mark、卸系统盘前 exit_sweep、
#    卸完还挂着就 exit_holders 再卸一次；不再有按起来时间过滤的旧代码（st0 / ps0）
#  2 实跑（Linux /proc）：
#    a 旧一轮在 stop 开始之前、之后派出的子 shell、命令行里没有 $VD/boot/ 的子孙（sleep）、--exit 后备入口：全部结束
#    b 退出过程中新点的启动（VD_EXIT_WAIT=1 在等的、VD_T0 晚于 stop 开始的、还没脱离的）和它们的子进程：不动
#    c 调用 stop 的祖先、stop 自己派出去的后台任务：不动
#    d 卸系统盘失败：exit_holders 找出开着系统盘里文件的进程，记进 last-stop.log（pid 和命令行），是我们的就结束，再卸一次成功；
#      别人的进程（Kindle 自己的）只记下、不动
# 用法：sh tests/exit_sweep_test.sh   全过返回 0（和完整版 tests/exit-sweep-test.sh 同一份，只是 LINES 默认 host/boot）
cd "$(dirname "$0")/.." || exit 2
fail=0
bad() { echo "FAIL: $*"; fail=1; }
LINES=${LINES:-host/boot}
blk() { awk '/^# ---- 退出清理：/ { p = 1 } p { print } /^# ---- 退出清理 结束/ { exit }' "$1"; }
B0=
for L in $LINES; do
    C=$L/lib/common.sh; S=$L/stop.sh
    sh -n $C || bad "syntax $C"; sh -n $S || bad "syntax $S"
    b=$(blk $C); [ -n "$b" ] || { bad "$C: exit sweep block missing"; continue; }
    if [ -z "$B0" ]; then B0=$b; else [ "$b" = "$B0" ] || bad "$C: exit sweep block differs from the first line"; fi
    # 老机型的 busybox 1.28 ash 解析不了跨行的 case 模式 / ${x#*换行…}（0.9.159 门禁：common.sh 报 missing '}'，Android 起不来）：
    # 这一段里除了注释、函数头和收尾的 }，不许有顶格的行（跨行字符串的续行）
    printf '%s\n' "$b" | grep -nvE '^([ \t]|#|$|[a-z_]+\(\) \{|\}$)' | head -3 | grep . && bad "$C: exit sweep block has a multi-line string (old busybox ash cannot parse it)"
    grep -q 'st0=\$(awk\|ps0=\$(awk' $S && bad "$S: still filters by start time (st0 / ps0)"
    m=$(grep -n '^type vx_mark >/dev/null 2>&1 && vx_mark' $S | head -1 | cut -d: -f1)
    c=$(grep -n '^\. "\$VD/boot/lib/common.sh"' $S | head -1 | cut -d: -f1)
    [ -n "$m" ] && [ -n "$c" ] && [ $((c + 1)) = "$m" ] || bad "$S: vx_mark must come right after loading common.sh ($c / $m)"
    e=$(grep -n '^    exit_sweep$' $S | head -1 | cut -d: -f1)
    u=$(grep -n '^storage_umount$' $S | head -1 | cut -d: -f1)
    h=$(grep -n '^if storage_held; then$' $S | head -1 | cut -d: -f1)
    x=$(grep -n '^    exit_holders$' $S | head -1 | cut -d: -f1)
    u2=$(awk -v h="${h:-0}" 'NR > h && /^    storage_umount$/ { print NR; exit }' $S)
    [ -n "$e" ] && [ -n "$u" ] && [ -n "$h" ] && [ -n "$x" ] && [ -n "$u2" ] && [ "$e" -lt "$u" ] && [ "$u" -lt "$h" ] && [ "$h" -lt "$x" ] && [ "$x" -lt "$u2" ] \
        || bad "$S: order must be exit_sweep ($e) < storage_umount ($u) < if storage_held ($h) < exit_holders ($x) < storage_umount ($u2)"
    awk -v e="${e:-0}" 'NR < e' $S | tail -n 8 | grep -q '^elif \[ -z "\$RS" \]; then$' || bad "$S: exit_sweep must be in the normal-exit branch (not restart)"
    # 命令监听在子 shell 里 do_exit：监听自己（stop.sh 的祖先，不会被杀）开着的 $LOG 要先挪开，冻结返回以后再接回
    awk '/\( trap - TERM INT; do_exit \) <\/dev\/null$/ { if (prev ~ /^ *exec >>\/tmp\/veradroid(-mini)?-stop\.log 2>&1$/) ok = 1; n++ } { prev = $0 } END { exit !(n == 1 && ok) }' $L/lib/cmd.sh \
        || bad "$L/lib/cmd.sh: the command listener must move its own output off \$LOG before running do_exit in a subshell"
    grep -A2 '( trap - TERM INT; do_exit ) </dev/null$' $L/lib/cmd.sh | grep -q 'exec >>"\$LOG" 2>&1' || bad "$L/lib/cmd.sh: listener does not reopen \$LOG after a freeze return"
    grep -q 'umount -l "\$SYS"' $S || bad "$S: no lazy detach when the image is still held after the second try"
    # P0 loopd0 holder 防回归：veradroid.sh / stop.sh / log_release 必须切到 /（不占 $VD/$SYS 的 cwd）；
    # veradroid.sh 在 stop.sh 运行期间不能提前打开 $LOG；vx_newstart 对已脱离但无 VD_T0 的旧进程不能误判为新启动
    grep -q '^cd / 2>/dev/null || true$' $L/veradroid.sh || bad "$L/veradroid.sh: must cd / to avoid holding \$VD/\$SYS cwd"
    grep -q '^cd / 2>/dev/null || true$' $S || bad "$S: must cd / to avoid holding \$VD/\$SYS cwd"
    grep -q 'log_release().*cd /' $L/lib/watchdog.sh || bad "$L/lib/watchdog.sh: log_release must cd /"
    awk '/_st_p=.*veradroid-mini-stop\.pid/ { a = NR } /elif.*exec >>\$LOG 2>&1/ { b = NR } END { exit !(a && b && a < b) }' $L/veradroid.sh \
        || bad "$L/veradroid.sh: must avoid opening \$LOG while a previous stop.sh is running"
    awk '/^vx_newstart\(\)/,/^}/' $C | grep -q 'return 1' && awk '/if printf.*VERADROID_DETACHED=1/,/^    fi$/' $C | grep -q 'return 1' \
        || bad "$C: vx_newstart must return 1 when VERADROID_DETACHED=1 has no valid VD_T0"
done
[ $fail = 0 ] && echo "ok static ($LINES)"

if [ ! -r /proc/self/environ ] || [ "$(uname)" != Linux ]; then echo "skip runtime (no /proc here)"; [ $fail = 0 ] && echo "PASS exit-sweep"; exit $fail; fi
T=$(mktemp -d) || exit 2
VD=$T/vd; SYS=$T/sys
mkdir -p $VD/boot $SYS
# 收尾：命令行里带 $T 的进程和它们的子孙（sleep 1 之类）全部结束，不留着占住调用方的输出
cleanup() {
    ps -eo pid=,ppid=,args= 2>/dev/null | awk -v t="$T" -v me=$$ '
        { pid[NR] = $1; pp[NR] = $2; if (index($0, t) && $1 != me) k[$1] = 1 }
        END { do { c = 0; for (i = 1; i <= NR; i++) if (!(pid[i] in k) && (pp[i] in k)) { k[pid[i]] = 1; c = 1 } } while (c); for (p in k) print p }' |
        while read -r p; do kill -9 $p 2>/dev/null; done
    rm -rf "$T"
}
trap cleanup EXIT
printf '%s\n' "$B0" > $T/sweep.sh
up() { cut -d' ' -f1 /proc/uptime; }
# 假的 veradroid.sh：ROLE 决定做什么，命令行都是 “sh $VD/boot/veradroid.sh …”
cat > $VD/boot/veradroid.sh <<EOF
case "\$ROLE" in
old)    # 旧一轮：开始前已经有一个子 shell 和一个开着日志的 sleep；收到 late 以后再派一个子 shell、一个 sleep
        ( while :; do sleep 1; done ) & echo \$! > $T/old.sub0
        sleep 300 >> $SYS/veradroid.log & echo \$! > $T/old.sleep0
        while [ ! -f $T/late ]; do sleep 0.1; done
        ( while :; do sleep 1; done ) & echo \$! > $T/old.sub1
        sleep 301 >> $SYS/veradroid.log & echo \$! > $T/old.sleep1
        touch $T/late.done; wait ;;
caller) # 调 stop 的祖先（cmd 监听 / do_exit）：同步跑 stop
        ROLE= sh $VD/boot/stop.sh; echo \$? > $T/caller.rc; exec sleep 300 ;;
new)    # 新点的启动：在等 stop 结束，自己也派一个子 shell
        ( while :; do sleep 1; done ) & echo \$! > $T/new.\$TAG.sub
        wait ;;
xexit)  sleep 300 ;;      # --exit 后备入口：shell 自己留着（命令行带 $VD/boot/），sleep 是它的子进程
*)      exec sleep 300 ;;
esac
EOF
# 假的 stop.sh：开始时 vx_mark，派一个自己的后台任务，等测试准备好以后 exit_sweep
cat > $VD/boot/stop.sh <<EOF
VD=$VD; SYS=$SYS
t() { echo "\$*" >> $T/t.log; }
img_loops() { :; }
. $T/sweep.sh
vx_mark; echo \$\$ > $T/stop.pid; touch $T/marked
( while :; do sleep 1; done ) & echo \$! > $T/stop.bg
while [ ! -f $T/go ]; do sleep 0.1; done
exit_sweep
touch $T/swept
EOF
OLDT=$(awk -v u="$(up)" 'BEGIN { printf "%.2f", u - 100 }')
env -i ROLE=old VERADROID_DETACHED=1 VD_T0=$OLDT PATH="$PATH" sh $VD/boot/veradroid.sh home & echo $! > $T/old.main
env -i ROLE=caller VERADROID_DETACHED=1 VD_T0=$OLDT PATH="$PATH" sh $VD/boot/veradroid.sh home & echo $! > $T/caller
i=0; while [ ! -f $T/marked ] || [ ! -f $T/old.sleep0 ]; do sleep 0.1; i=$((i + 1)); [ $i -gt 100 ] && { echo "FAIL: setup timeout"; exit 1; }; done
sleep 0.2
touch $T/late
env -i ROLE=new TAG=wait VD_EXIT_WAIT=1 PATH="$PATH" sh $VD/boot/veradroid.sh home & echo $! > $T/new.wait
env -i ROLE=new TAG=det VERADROID_DETACHED=1 VD_T0="$(up)" PATH="$PATH" sh $VD/boot/veradroid.sh home & echo $! > $T/new.det
env -i ROLE=new TAG=pre PATH="$PATH" sh $VD/boot/veradroid.sh home & echo $! > $T/new.pre
env -i ROLE=xexit VERADROID_DETACHED=1 VD_T0="$(up)" PATH="$PATH" sh $VD/boot/veradroid.sh --exit & echo $! > $T/exitfb
i=0; while [ ! -f $T/late.done ] || [ ! -f $T/new.wait.sub ] || [ ! -f $T/new.det.sub ] || [ ! -f $T/new.pre.sub ]; do sleep 0.1; i=$((i + 1)); [ $i -gt 100 ] && { echo "FAIL: setup timeout 2"; exit 1; }; done
cat $T/old.* $T/new.* $T/caller $T/exitfb $T/stop.bg $T/stop.pid > $T/pids 2>/dev/null
touch $T/go
i=0; while [ ! -f $T/swept ]; do sleep 0.1; i=$((i + 1)); [ $i -gt 150 ] && { echo "FAIL: sweep timeout"; break; }; done
sleep 0.3
gone() { for f in "$@"; do p=$(cat $T/$f); kill -0 $p 2>/dev/null && [ "$(awk '{print $3}' /proc/$p/stat 2>/dev/null)" != Z ] && bad "$f (pid $p) should have been ended"; done; }
alive() { for f in "$@"; do p=$(cat $T/$f); kill -0 $p 2>/dev/null && [ "$(awk '{print $3}' /proc/$p/stat 2>/dev/null)" != Z ] || bad "$f (pid $p) should still be running"; done; }
gone old.main old.sub0 old.sleep0 old.sub1 old.sleep1 exitfb
alive caller stop.bg new.wait new.wait.sub new.det new.det.sub new.pre new.pre.sub
grep -q 'stop: ended leftover VeraDroid processes still holding the user store:' $VD/last-stop.log || bad "no 'ended leftover' line in last-stop.log"
grep -q "stop: kept a start the user tapped during the exit:" $VD/last-stop.log || bad "no 'kept a start' line in last-stop.log"
[ $fail = 0 ] && echo "ok sweep: late children of the exiting run ended, new starts / caller / stop's own background job kept"

# d 卸系统盘失败重试：stop.sh 里 “if storage_held; then … fi” 原样截出来，storage_umount / storage_held 换成假的
for p in $(cat $T/pids); do kill -9 $p 2>/dev/null; done
: > $VD/last-stop.log
# 这一段的两个占用者从 $T 外面起（命令行里没有 $T）：单独记下，收尾时结束
S1=$(echo $LINES | cut -d' ' -f1)/stop.sh
awk '/^if storage_held; then$/ { p = 1 } p { print } p && /^fi$/ { exit }' $S1 > $T/retry.sh
[ -s $T/retry.sh ] || bad "retry block not found in $S1"
cp "$(command -v sleep)" $T/kindled          # 别人的进程：命令行不是我们的、父进程也不是
sleep 302 >> $SYS/veradroid.log & echo $! > $T/h.ours        # 我们的：开着系统盘上的日志
$T/kindled 303 >> $SYS/other.log & echo $! > $T/h.other
echo "$(cat $T/h.ours) $(cat $T/h.other)" > $T/pids
trap 'kill -9 $(cat $T/pids) 2>/dev/null; cleanup' EXIT
: > $T/mounted
cat > $T/drv.sh <<EOF
VD=$VD; SYS=$SYS
t() { echo "\$*" >> $T/t.log; }
img_loops() { :; }
kmsg() { :; }
. $T/sweep.sh
vx_mark
# 假的卸载：还有我们的进程开着 \$SYS/veradroid.log 就算 busy
storage_umount() {
    for d in /proc/[0-9]*; do ls -l \$d/fd 2>/dev/null | grep -q -- "-> $SYS/veradroid.log" && { echo busy >> $T/umount.log; return 0; }; done
    rm -f $T/mounted; echo ok >> $T/umount.log
}
storage_held() { [ -f $T/mounted ]; }
storage_umount
$(cat $T/retry.sh)
storage_held && echo STILL || echo RELEASED
EOF
out=$(sh $T/drv.sh)
[ "$out" = RELEASED ] || bad "retry: image still held after exit_holders ($out; $(tr '\n' ' ' < $T/umount.log))"
[ "$(tr '\n' ' ' < $T/umount.log)" = "busy ok " ] || bad "retry: expected one busy try then ok, got $(tr '\n' ' ' < $T/umount.log)"
sleep 0.2
gone h.ours; alive h.other
grep -q "holders ended: $(cat $T/h.ours):sleep 302 ($SYS/veradroid.log)" $VD/last-stop.log || bad "retry: holder not logged with pid / command / file: $(cat $VD/last-stop.log)"
grep -q "not ours, left alone: $(cat $T/h.other):$T/kindled 303" $VD/last-stop.log || bad "retry: foreign holder not logged as left alone"
[ $fail = 0 ] && echo "ok retry: holder of the system image logged, ended, second unmount released it; foreign process left alone"
[ $fail = 0 ] && echo "PASS exit-sweep"
exit $fail
