#!/bin/sh
# 启动容器时 freezer 组还冻着（完整版和 Mini 是同一个组）：启动脚本自己不进组，先解冻，子进程进组后进程号不变
R=$(cd "$(dirname "$0")/.." && pwd)
fail=0
for D in "$R/host/boot/lib"; do
    T=$(mktemp -d); W=$T/w; FZ=$W/freezer/vd; LOG=$T/log; mkdir -p $FZ
    t() { echo "$*" >> $LOG; }; usleep() { :; }
    . "$D/freeze.sh"
    freezer_setup() { mkdir -p $FZ; }
    echo cgroup > $W/fzmode; echo FROZEN > $FZ/freezer.state; : > $FZ/tasks
    freezer_spawn sh -c 'echo "$$ $1" > "$2"' x "a b" $T/out; wait $FZ_PID
    [ "$(cat $FZ/freezer.state)" = THAWED ] || { echo "FAIL $D 没解冻"; fail=1; }
    [ "$(cat $T/out)" = "$FZ_PID a b" ] || { echo "FAIL $D 进程号或参数变了：$(cat $T/out) / $FZ_PID"; fail=1; }
    [ "$(cat $FZ/tasks)" = "$FZ_PID" ] || { echo "FAIL $D 进组的不是子进程"; fail=1; }
    grep -q 'still frozen' $LOG || { echo "FAIL $D 没记日志"; fail=1; }
    # 没冻着：不写状态、不记日志
    echo THAWED > $FZ/freezer.state; : > $LOG; freezer_ready; [ -s $LOG ] && { echo "FAIL $D 没冻也记日志"; fail=1; }
    # 信号模式（老内核没有 freezer）：不写 tasks
    echo signal > $W/fzmode; rm -f $FZ/tasks; freezer_spawn true; wait $FZ_PID || { echo "FAIL $D 信号模式起不来"; fail=1; }
    [ -e $FZ/tasks ] && { echo "FAIL $D 信号模式写了 tasks"; fail=1; }
    rm -rf "$T"
    grep -nE '^[^#]*freezer_enter' "$D"/*.sh && { echo "FAIL $D 启动脚本又自己进组了"; fail=1; }
    [ "$(grep -c '^ *freezer_spawn ' "$D/container.sh")" = 2 ] || { echo "FAIL $D container.sh 没用 freezer_spawn"; fail=1; }
done
[ $fail = 0 ] && echo "PASS freezer_start_test"; exit $fail
