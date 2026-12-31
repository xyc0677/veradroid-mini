#!/bin/sh
# #418 / #417（KO2）：回 Kindle（命令监听里的 do_exit）还没做完就又点了入口，不能和它抢着停 / 起 Kindle 界面。
#  1 入口最前面（快速恢复和脱离之前）认 $W/exiting/pid：那个进程还活着、命令行是 veradroid.sh 就等它做完（有上限）
#  2 等之前先脱离启动环境（exec env -i VD_EXIT_WAIT=1 ... setsid），书库 / KUAL 不会被挂住；--in-ns / --in-chroot / --exit 不等
#  3 有 /proc 的机器上实跑：假的 do_exit 进程活着时等到它结束、写一行 start.log；没有 exiting 时一点不等
# 用法：sh tests/exit_wait_test.sh   全过返回 0
cd "$(dirname "$0")/.." || exit 2
V=host/boot/veradroid.sh
fail() { echo "FAIL: $*"; exit 1; }
sh -n $V || fail "syntax $V"
w=$(grep -n '^_xp=\$(cat /dev/shm/veradroid-mini/exiting/pid' $V | head -1 | cut -d: -f1)
f=$(grep -n '^if { \[ -z "\$1" \] || \[ "\$1" = home \]; } && \[ -z "\$VERADROID_DETACHED" \]' $V | head -1 | cut -d: -f1)
d=$(grep -n 'exec env -i VERADROID_DETACHED=1' $V | head -1 | cut -d: -f1)
l=$(grep -n '^\. "\$VD/boot/lib/common.sh"' $V | head -1 | cut -d: -f1)
[ -n "$w" ] && [ -n "$f" ] && [ -n "$d" ] && [ -n "$l" ] && [ "$w" -lt "$f" ] && [ "$f" -lt "$d" ] && [ "$d" -lt "$l" ] \
    || fail "exit wait ($w) must come before the fast thaw ($f), the detach ($d) and the libs ($l)"
blk=$(awk '/^# 回 Kindle 还没做完就又点了入口/ { p = 1 } p { print } p && /^esac$/ { exit }' $V)
[ -n "$blk" ] || fail "block not found"
echo "$blk" | grep -q 'case "\$1" in --in-ns|--in-chroot|--exit) ;; \*)' || fail "--in-ns / --in-chroot / --exit must not wait"
echo "$blk" | grep -q 'exec env -i VD_EXIT_WAIT=1 PATH="\$PATH" setsid sh "\$0" "\$@" </dev/null' || fail "does not detach before waiting"
echo "$blk" | grep -q 'grep -q "veradroid.sh" /proc/\$_xp/cmdline' || fail "does not check the waiting pid is veradroid.sh (pid reuse)"
echo "$blk" | grep -q '_xi -lt 180' || fail "wait has no upper bound"
echo "$blk" | grep -qE '(^|[;&|] *)(t|vd_slog|settings_load|splash) ' && fail "uses a library function before the libs are loaded"
echo "ok static"
if [ -r /proc/self/cmdline ] && command -v usleep >/dev/null 2>&1; then
    T=$(mktemp -d) || exit 2
    trap 'rm -rf "$T"' EXIT
    mkdir -p $T/shm/exiting $T/logs
    printf '%s\n' "$blk" | sed -e "s#/dev/shm/veradroid-mini#$T/shm#g" -e "s#/mnt/base-us/veradroid-mini/logs#$T/logs#g" > $T/blk.sh
    printf 'echo REACHED\n' >> $T/blk.sh
    printf 'sleep 2\n' > $T/veradroid.sh
    # 没有 exiting：不等
    t0=$(date +%s); out=$(VD_EXIT_WAIT=1 sh $T/blk.sh home); t1=$(date +%s)
    [ "$out" = REACHED ] && [ $((t1 - t0)) -le 1 ] || fail "no exiting: out='$out' took $((t1 - t0)) s"
    # do_exit（命令行带 veradroid.sh）活着：等它结束
    sh $T/veradroid.sh & xp=$!
    echo $xp > $T/shm/exiting/pid
    t0=$(date +%s); out=$(VD_EXIT_WAIT=1 sh $T/blk.sh home); t1=$(date +%s)
    [ "$out" = REACHED ] && [ $((t1 - t0)) -ge 1 ] || fail "exiting alive: out='$out' took $((t1 - t0)) s"
    kill -0 $xp 2>/dev/null && fail "returned before the do_exit process ended"
    grep -q "return to kindle (pid $xp) still running, waited" $T/logs/start.log || fail "no start.log line"
    # 进程已经没了（do_exit 做完，exiting 要等 start_helpers 才删）：不等
    t0=$(date +%s); out=$(VD_EXIT_WAIT=1 sh $T/blk.sh home); t1=$(date +%s)
    [ "$out" = REACHED ] && [ $((t1 - t0)) -le 1 ] || fail "stale exiting: out='$out' took $((t1 - t0)) s"
    # --exit 自己不等
    sh $T/veradroid.sh & xp=$!; echo $xp > $T/shm/exiting/pid
    t0=$(date +%s); out=$(sh $T/blk.sh --exit); t1=$(date +%s); kill $xp 2>/dev/null
    [ "$out" = REACHED ] && [ $((t1 - t0)) -le 1 ] || fail "--exit waited"
    echo "ok runtime"
else
    echo "skip runtime (no /proc or usleep here)"
fi
echo "PASS exit_wait"
