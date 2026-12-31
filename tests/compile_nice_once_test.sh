#!/bin/sh
# 编译看护（compile.sh compile_babysit）：编译程序的线程只调一次优先级，以后每 2 秒一轮不再重复起 renice / ionice
# （走查 12-25：编译期间约 550 个进程 / 分）。新出现的线程、换了一个编译进程（进程号不同）照样处理。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
C=host/boot/lib/compile.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
awk '/case "\$cbs_niced" in/ { f = 1 } END { exit !f }' $C || F "compile_babysit does not remember which threads it already reniced"
grep -q 'killed=; cbs_niced=" ";' $C || F "cbs_niced must be reset at the start of every babysit"
# 把那个 for 循环取出来，/proc 换成假的目录跑
awk '/for tk in \/proc\/\$p\/task\/\*; do/ { on = 1 } on { print } on && /^            done$/ { exit }' $C | sed "s#/proc/\$p/task#$T/proc/\$p/task#" > $T/loop.sh
[ -s $T/loop.sh ] || { echo "FAIL cannot extract the renice loop"; exit 1; }
cat > $T/run.sh <<'EOF'
: > $T/calls
renice() { echo renice >> $T/calls; }
ionice() { echo ionice >> $T/calls; }
n() { wc -l < $T/calls | tr -d ' '; }
cbs_niced=" "
mkdir -p $T/proc/100/task/100 $T/proc/100/task/101
p=100; . $T/loop.sh; a=$(n)                       # 两个线程：各调一次
p=100; . $T/loop.sh; . $T/loop.sh; b=$(n)         # 再来两轮：不再调
mkdir -p $T/proc/100/task/102; . $T/loop.sh; c=$(n)   # 新线程：只调它
mkdir -p $T/proc/200/task/100; p=200; . $T/loop.sh; d=$(n)   # 另一个编译进程，线程号碰巧一样：照样调
echo "$a $b $c $d"
EOF
o=$(T=$T sh $T/run.sh 2>&1)
[ "$o" = "4 4 6 8" ] || F "renice / ionice calls after each step: [$o], want [4 4 6 8]"
# 看护循环里认“这个编译进程是不是在编这个应用”：认出来一次就记住，不再每轮给每个打开的文件起 readlink
sed -n '/^compile_match_cached() {/,/^}/p' $C > $T/cmc.sh
grep -q '^compile_match_cached() {' $T/cmc.sh || F "compile_match_cached missing"
cat > $T/cmc_run.sh <<'EOF'
. $T/cmc.sh
: > $T/m
compile_match_pid() { echo x >> $T/m; [ "$1" = 100 ]; }
n() { wc -l < $T/m | tr -d ' '; }
CMC_YES=" "
compile_match_cached 100 pkg.a && a=y; compile_match_cached 100 pkg.a && b=y; compile_match_cached 100 pkg.a; c=$(n)   # 认一次
compile_match_cached 200 pkg.a || d=n; compile_match_cached 200 pkg.a || e=n; f=$(n)                              # “不是”的每次重认
compile_match_cached 100 pkg.b; g=$(n)                                                                             # 换一个应用名：重认
echo "$a$b $c $d$e $f $g"
EOF
o=$(T=$T sh $T/cmc_run.sh 2>&1)
[ "$o" = "yy 1 nn 3 4" ] || F "compile_match_cached: [$o], want [yy 1 nn 3 4]"
grep -q 'killed=; cbs_niced=" "; CMC_YES=" ";' $C || F "CMC_YES must be reset at the start of every babysit"
[ "$(sed -n '/^compile_babysit() {/,/^}/p' $C | grep -c 'compile_match_pid ')" = 0 ] || F "compile_babysit still calls compile_match_pid directly"
[ $fail = 0 ] && echo "=== compile_nice_once_test: PASS ===" || { echo "=== compile_nice_once_test: FAIL ==="; exit 1; }
