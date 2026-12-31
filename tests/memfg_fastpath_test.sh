#!/bin/sh
# 前台应用保护（memkeep.sh mem_fg_protect）：已经放进 vdfg 以后不用每轮整套重查。以前用 [ -s cgroup.procs ] 判断组里有没有进程，
# cgroup 的文件大小永远是 0，判断从不成立，每轮都扫全部进程。现在内建读第一行；每 MEM_FG_FULL（6）轮整套查一次；
# 组里空了、强制（force）时马上整套查。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
M=host/boot/lib/memkeep.sh
{ grep '^fis() {' $M; grep '^rd() {' $M; sed -n '/^mem_fg_protect() {/,/^}/p' $M; } > $T/fn.sh
grep -q '^mem_fg_protect() {' $T/fn.sh || { echo "FAIL cannot extract mem_fg_protect"; exit 1; }
grep -q '\[ -s "\$MEMFG_CG/cgroup.procs" \]' $T/fn.sh && F "still uses -s on a cgroup file (always size 0 on real cgroupfs)"
cat > $T/run.sh <<'EOF'
W=$T/w; mkdir -p $W $T/cg; : > $T/cg/memory.swappiness; : > $T/cg/cgroup.procs
MEMFG_CG=$T/cg/vdfg; MEMKEEP_CG=$T/cg/vdkeep
. $T/fn.sh
: > $T/full
bg_pkg_pids() { echo x >> $T/full; echo 8002; }
pidof() { return 1; }
n() { wc -l < $T/full | tr -d ' '; }
mem_fg_protect com.tencent.weread.eink; a=$(n)                       # 第一次：整套
i=0; while [ $i -lt 5 ]; do mem_fg_protect com.tencent.weread.eink; i=$((i + 1)); done; b=$(n)   # 接下来 5 轮：不查
mem_fg_protect com.tencent.weread.eink; c=$(n)                       # 第 6 轮：整套查一次
mem_fg_protect com.tencent.weread.eink; : > $MEMFG_CG/cgroup.procs; mem_fg_protect com.tencent.weread.eink; d=$(n)   # 组里空了：马上查
mem_fg_protect force com.tencent.weread.eink; e=$(n)                 # 强制：查
MEM_FG_FULL=0; mem_fg_protect com.tencent.weread.eink; f=$(n)        # 设成 0 不能除零
echo "$a $b $c $d $e ok$f sw=$(cat $MEMFG_CG/memory.swappiness) pid=$(cat $MEMFG_CG/cgroup.procs)"
EOF
o=$(T=$T sh $T/run.sh 2>&1)
case "$o" in "1 1 2 3 4 ok"*" sw=10 pid=8002") ;; *) F "full checks after each step: [$o], want [1 1 2 3 4 ok… sw=10 pid=8002]" ;; esac
case "$o" in *"division by zero"*|*"arithmetic"*) F "MEM_FG_FULL=0 breaks the arithmetic: [$o]" ;; esac
# Mini 的微信读书主进程在 vdkeep 里：vdfg 一直是空的，也要走快路径（走查 0.4.125：每轮照旧整套查）
cat > $T/run2.sh <<'EOF'
W=$T/w2; mkdir -p $W $T/cg2/vdkeep; : > $T/cg2/memory.swappiness; : > $T/cg2/cgroup.procs; echo 8002 > $T/cg2/vdkeep/cgroup.procs
MEMFG_CG=$T/cg2/vdfg; MEMKEEP_CG=$T/cg2/vdkeep
. $T/fn.sh
: > $T/full2
bg_pkg_pids() { echo x >> $T/full2; echo 8002; }
pidof() { return 1; }
n() { wc -l < $T/full2 | tr -d ' '; }
mem_fg_protect com.tencent.weread.eink; a=$(n)
i=0; while [ $i -lt 5 ]; do mem_fg_protect com.tencent.weread.eink; i=$((i + 1)); done; b=$(n)
mem_fg_protect com.tencent.weread.eink; c=$(n)
echo "$a $b $c procs=[$(cat $MEMFG_CG/cgroup.procs 2>/dev/null)]"
EOF
o=$(T=$T sh $T/run2.sh 2>&1)
[ "$o" = "1 1 2 procs=[]" ] || F "all processes already in vdkeep: fast path must still apply: [$o], want [1 1 2 procs=[]]"
[ $fail = 0 ] && echo "=== memfg_fastpath_test: PASS ===" || { echo "=== memfg_fastpath_test: FAIL ==="; exit 1; }
