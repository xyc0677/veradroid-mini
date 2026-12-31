#!/bin/sh
# 解冻提速（x10-thaw），不需要设备：
#  1 入口先脱离（exec env -i ... setsid）再加载库：脱离那段在第一个 ". $VD/boot/lib/common.sh" 之前，不读任何库
#  2 解冻后不再固定等 1 秒才放开显示桥；放开时整屏闪刷（FULL），顶部留白刚让回去时才等
#  4 android_unusable 一次读完进程名；5 wd_hold 一次 grep + 缓存；6 书库入口快速恢复交给命令监听（返回 Kindle 时监听不退出）
#  3 perf_mark 只在 /dev/shm/vdperf 在时写；解冻路径每一步都有打点
# 用法：sh tests/thaw_fast_test.sh   全过返回 0
cd "$(dirname "$0")/.." || exit 2
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
B=host/boot; V=$B/veradroid.sh
for f in $V $B/lib/common.sh $B/lib/freeze.sh $B/lib/cmd.sh; do sh -n $f || fail "syntax $f"; done

# 1 先脱离再加载库
d=$(grep -nE 'exec env -i VERADROID_DETACHED=1 ([A-Z_0-9]+="[^"]*" )*PATH="\$PATH" setsid sh "\$0" "\$@" </dev/null' $V | head -1 | cut -d: -f1)
l=$(grep -n '^\. "\$VD/boot/lib/common.sh"' $V | head -1 | cut -d: -f1)
[ -n "$d" ] && [ -n "$l" ] && [ "$d" -lt "$l" ] || fail "detach ($d) is not before loading the libs ($l)"
sed -n "1,${d}p" $V | grep -qE '(^|[;&|] *)(t|vd_slog|settings_load|splash) ' && fail "the early detach uses a function from the libs"
sed -n "1,${d}p" $V | grep -q 'case "\$1" in --in-ns|--in-chroot|--exit) ;;' || fail "early detach also runs for --in-ns / --in-chroot / --exit"
# 真跑一遍脱离那段：脱离后的进程带 VERADROID_DETACHED=1、参数不变，start.log 写在 Mini 自己的目录
mkdir -p $T/b; sed -n "1,$((d + 2))p" $V | sed "s#/mnt/base-us/veradroid-mini/logs/start.log#$T/start.log#" > $T/b/v.sh
printf 'echo "DETACHED=$VERADROID_DETACHED ARGS=$*"\n}\n' >> $T/b/v.sh
mkdir -p $T/bin; printf '#!/bin/sh\nexec "$@"\n' > $T/bin/setsid; chmod +x $T/bin/setsid   # 没有 setsid 的开发机（macOS）
out=$(PATH="$PATH:$T/bin" sh $T/b/v.sh home 2>&1); case "$out" in *"DETACHED=1 ARGS=home"*) ;; *) fail "detached run printed '$out'" ;; esac
grep -q 'start requested (home)' $T/start.log || fail "no start.log line before detaching"
out=$(VERADROID_DETACHED=1 sh $T/b/v.sh x 2>&1); [ "$out" = "DETACHED=1 ARGS=x" ] || fail "already detached: '$out'"

# 2 解冻放开显示桥
blk=$(awk '/t "thaw requested"/{p=1} p{print} p && /t "thawed"/{exit}' $V)
[ -n "$blk" ] || fail "thaw block not found"
printf '%s\n' "$blk" | grep -q '( sleep 1; rm -f \$X/ctl/sleep' && fail "thaw still waits a fixed 1 s before releasing the display"
printf '%s\n' "$blk" | grep -q 'splash "正在恢复"' && fail "thaw still draws the 正在恢复 splash"
printf '%s\n' "$blk" | grep -q 'rm -f \$X/ctl/sleep; epd_send FULL' || fail "thaw release does not flash (FULL)"
printf '%s\n' "$blk" | grep -q '\[ -s \$W/topgap.cur \] && _thd=1' || fail "top gap reflow is no longer hidden behind the 1 s"

# 3 perf_mark
grep -q '^perf_mark() { \[ -f /dev/shm/vdperf \] && t "perf: \$\*"; return 0; }' $B/lib/common.sh || fail "perf_mark missing / not gated by /dev/shm/vdperf"
for m in "framework_stop done" "android_thaw done" "start_helpers done"; do printf '%s\n' "$blk" | grep -q "perf_mark \"thaw: $m\"" || fail "no perf mark '$m'"; done
# 4 android_unusable 一次读完进程名（不再每个进程一个 cat）：用假的 /proc 跑真函数
fn() { awk -v n="$2" '$0 ~ "^" n "\\(\\) \\{" { p = 1 } p { print } p && /^}/ { exit }' "$1"; }
eval "$(fn $V android_unusable)"; type android_unusable >/dev/null 2>&1 || fail "android_unusable not found"
fn $V android_unusable | grep -q 'case "$(cat $au_pr/$au_p/comm' && fail "android_unusable still forks a cat per process"
t() { :; }; W=$T/w; FZ=$T/fz; VD_TEST_PROC=$T/proc; P=1; mkdir -p $W $FZ; : > $W/booted
mkp() { mkdir -p $T/proc/$1; echo "$2" > $T/proc/$1/comm; }
mkp 1 init; mkp 10 zygote; mkp 11 system_server; mkp 12 surfaceflinger; mkp 13 com.tencent.weread.eink; echo 1000 > $T/proc/uptime
printf '1\n10\n11\n12\n13\n' > $FZ/cgroup.procs
[ -z "$(android_unusable)" ] || fail "healthy android called unusable: $(android_unusable)"
printf '1\n10\n12\n13\n' > $FZ/cgroup.procs; : > $W/frozen
case "$(android_unusable)" in *"system_server is gone"*) ;; *) fail "missing system_server (frozen) not reported" ;; esac
printf '1\n10\n11\n13\n' > $FZ/cgroup.procs
case "$(android_unusable)" in *"surfaceflinger is gone"*) ;; *) fail "missing surfaceflinger (frozen) not reported" ;; esac
mkp 11 system_server_x; printf '1\n11\n12\n' > $FZ/cgroup.procs
case "$(android_unusable)" in *"system_server is gone"*) ;; *) fail "a process merely named like system_server counted" ;; esac
mkp 1 sh; case "$(android_unusable)" in *"not the container's init"*) ;; *) fail "pid reuse not reported" ;; esac

# 5 wd_hold：一次 grep 找 system_server / watchdog，结果缓存在 $W/wd.cache（读缓存不能往 stderr 写错）
F=$B/lib/freeze.sh
fn $F wd_hold | grep -q 'xargs grep -lx system_server' || fail "wd_hold does not find system_server with one grep"
fn $F wd_hold | grep -q 'grep -lx watchdog /proc/$ss/task/\*/comm' || fail "wd_hold does not find the watchdog thread with one grep"
fn $F wd_hold | grep -q 'for d in /proc/$ss/task/\*' && fail "wd_hold still forks a cat per thread"
fn $F wd_hold | grep -q '\[ -f \$W/wd.cache \] && read -r ss wt < \$W/wd.cache' || fail "wd.cache read is not guarded (prints an error when it is missing)"
# 6 书库入口快速恢复交给命令监听（同完整版 2.0.144）
C=$B/lib/cmd.sh
f=$(grep -nE 'echo "\$\(cat \$_fw/cmd.tok\) thaw( [^"]*)?" > \$_fw/kfb/ctl/cmd' $V | head -1 | cut -d: -f1)
[ -n "$f" ] && [ "$f" -lt "$d" ] || fail "fast thaw hand-off is not before the detach / lib loading"
sed -n "1,${f}p" $V | grep -q 'grep -qx "thaw $_fsig" $_fw/cmd.caps' || fail "fast thaw does not check that the listener runs the same scripts"
sed -n "1,${f}p" $V | grep -q '\[ ! -d /mnt/base-us/veradroid-mini/state/install.lock \]' || fail "fast thaw also taken while the installer holds its lock"
sed -n "1,${f}p" $V | grep -q '\[ -z "\$VD_NO_FAST_THAW" \]' || fail "no VD_NO_FAST_THAW switch"
grep -q '^vd_resume() {$' $V && grep -q '^vd_resume$' $V || fail "thaw / reopen not wrapped in vd_resume"
grep -q 'echo ${VD_SELF:-$$} > $W/thawing/pid' $V || fail "thaw lock does not record the listener subshell (VD_SELF)"
grep -q 'case "$c" in reclaim|appset|compile|dns|localupdate|storage|thaw)' $C || fail "thaw verb does not need the host secret"
grep -q 'echo "thaw $(ls -ln "$VD/boot/veradroid.sh" "$VD/boot/lib" 2>/dev/null | cksum' $C || fail "listener does not publish cmd.caps"
# 两边算签名的写法一样（同一组文件）
grep -q '_fsig=$(ls -ln "$_fvd/boot/veradroid.sh" "$_fvd/boot/lib" 2>/dev/null | cksum | cut -d' $V || fail "entry signature differs from the listener's"
grep -q '( trap - TERM INT; do_exit ) </dev/null' $C && grep -qE '\[ -f \$W/frozen \] \|\| exit 0( ;;)?$' $C || fail "exit does not keep the listener alive while frozen"
blk=$(awk '/^        thaw\)/{p=1} p{print} p && /;;$/{exit}' $C)
printf '%s\n' "$blk" | grep -q 'exec 3>&- 3<&-' || fail "thaw subshell keeps the FIFO open"
printf '%s\n' "$blk" | grep -q 'APP=$SYSTEM_APP; \[ -n "${SINGLE_APP:-}" \] && \[ "$SINGLE_APP" != none \] && APP=$SINGLE_APP' || fail "fast thaw does not pick the single app like the entry does"
grep -q '\$W/cmd.caps \$W/wd.cache' $B/stop.sh || fail "stop.sh leaves cmd.caps / wd.cache behind"
# 签名：脚本改了（冻结期间更新）就不一样
mkdir -p $T/vd/boot/lib; echo a > $T/vd/boot/veradroid.sh; echo b > $T/vd/boot/lib/x.sh
s1=$(ls -ln "$T/vd/boot/veradroid.sh" "$T/vd/boot/lib" 2>/dev/null | cksum | cut -d' ' -f1)
echo bb >> $T/vd/boot/lib/x.sh; touch -t 202001010000 $T/vd/boot/lib
s2=$(ls -ln "$T/vd/boot/veradroid.sh" "$T/vd/boot/lib" 2>/dev/null | cksum | cut -d' ' -f1)
[ "$s1" != "$s2" ] || fail "script signature did not change after a lib changed"
# 7 低内存 Mini 解冻：内存够时不等 cvm 退出；冻着时把换出去的页一次读回来（bin/vdswapin）
blk=$(awk '/t "thaw requested"/{p=1} p{print} p && /t "thawed"/{exit}' $V)
printf '%s\n' "$blk" | grep -q '\[ "${_tma:-0}" -ge "${THAW_CVM_WAIT_KB:-153600}" \]' || fail "thaw waits for cvm even when memory is plentiful"
printf '%s\n' "$blk" | awk '/fz_mem_unpark$/ { u = NR } /thaw_swapin$/ { s = NR } /^        android_thaw$/ { a = NR } END { exit !(u && s && a && u < s && s < a) }' \
    || fail "order must be fz_mem_unpark -> thaw_swapin -> android_thaw (pages read back while still frozen, after swappiness is restored)"
fn $F thaw_swapin | grep -q 'FROZEN|FREEZING' || fail "thaw_swapin runs on a thawed android"
fn $F thaw_swapin | grep -q '\[ "${THAW_SWAPIN:-0}" = 1 \] && \[ -x "$VD/bin/vdswapin" \] || return 0' || fail "thaw_swapin is not opt-in (THAW_SWAPIN=1) / has no binary check"
# 真跑 thaw_swapin：假的 vdswapin 记下参数
mkdir -p $T/vd/bin $T/fz2; printf '#!/bin/sh\necho "args $*"\n' > $T/vd/bin/vdswapin; chmod +x $T/vd/bin/vdswapin
eval "$(grep -E '^(fis|rd)\(\) \{' $F)"   # 读小文件的两个辅助函数（库文件开头）
eval "$(fn $F thaw_swapin)"
t() { echo "$*"; }
export THAW_SWAPIN=1
r=$(VD=$T/vd FZ=$T/fz2 W=$T/w SINGLE_APP=com.tencent.weread.eink thaw_swapin); [ -z "$r" ] || fail "thaw_swapin ran with the freezer not frozen: $r"
echo FROZEN > $T/fz2/freezer.state; rm -f $T/w/appprof.pkg
r=$(VD=$T/vd FZ=$T/fz2 W=$T/w SINGLE_APP=com.tencent.weread.eink thaw_swapin)
[ "$r" = "thaw: args -m 96 -f 48 system_server surfaceflinger com.tencent.weread.eink" ] || fail "thaw_swapin args: '$r'"
echo 'bad;pkg' > $T/w/appprof.pkg; r=$(VD=$T/vd FZ=$T/fz2 W=$T/w SINGLE_APP= thaw_swapin)
[ "$r" = "thaw: args -m 96 -f 48 system_server surfaceflinger" ] || fail "odd foreground package passed through: '$r'"
r=$(THAW_SWAPIN= VD=$T/vd FZ=$T/fz2 W=$T/w thaw_swapin); [ -z "$r" ] || fail "thaw_swapin runs without THAW_SWAPIN=1 (default must be off)"
# vdswapin.c：编得过（有 cc 时），只读 pagemap 里在 swap 的页（bit 62）
grep -q '1ULL << 62' tools/vdswapin.c || fail "vdswapin does not select swapped pages"
if command -v cc >/dev/null 2>&1; then cc -fsyntax-only -Wall -Wextra -Werror tools/vdswapin.c || fail "tools/vdswapin.c does not compile cleanly"; fi
echo "thaw_fast_test: all passed"
