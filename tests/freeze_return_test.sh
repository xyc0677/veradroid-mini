#!/bin/sh
# 低内存 Mini 返回 Kindle 时冻结、不再完全退出（perf/mini，settings.sh mini_freeze_return_ok、freeze.sh fz_mem_park）：
#  1. 512 MB（> 350 MB）单应用 + KINDLE_UI=stop：RETURN_MODE 默认 freeze（以前强制 off，每次回来都冷启动）
#  2. 256 MB（<= 350 MB）：照旧 off
#  3. 用户自己写了 RETURN_MODE=off：照旧 off；LOWMEM_FREEZE_RETURN=0：回到以前的 off
#  4. 不是单应用（SINGLE_APP=none）：照旧 off
#  5. fz_mem_park / fz_mem_unpark：vdkeep 的 swappiness 冻结时 100、解冻放回原值；没有 vdkeep 时什么都不做
# 用法：sh tests/freeze_return_test.sh   全过返回 0
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
res() { if [ "$1" = ok ]; then PASS=$((PASS + 1)); echo "PASS $2"; else FAIL=$((FAIL + 1)); echo "FAIL $2: $3"; fi; }
rm_case() { # 名字 内存kB settings.conf内容 [额外设置]
    T=$(mktemp -d); mkdir -p $T/w $T/x/ctl $T/sys $T/vd/boot $T/vd/models
    printf 'MemTotal:       %s kB\n' "$2" > $T/meminfo
    printf '%b' "$3" > $T/sys/settings.conf
    r=$(T=$T REPO_DIR=$REPO_DIR EXTRA="$4" sh -c '
        W=$T/w X=$T/x SYS=$T/sys VD=$T/vd LOG=/dev/null VD_MEMINFO=$T/meminfo
        . "$REPO_DIR/host/boot/lib/settings.sh"
        t() { :; }
        lowmem() { return 0; }
        kindle_ui_mode() { echo stop; }
        eval "$EXTRA"
        SINGLE_APP=${SINGLE_APP-com.tencent.weread.eink}
        settings_load >/dev/null 2>&1
        echo "$RETURN_MODE"' 2>/dev/null | tail -1)
    rm -rf "$T"
    echo "$r"
}
g=$(rm_case c1 503056 'SINGLE_APP=com.tencent.weread.eink\n'); [ "$g" = freeze ] && res ok c1-512mb-freeze || res bad c1-512mb-freeze "RETURN_MODE=$g"
g=$(rm_case c2 245000 'SINGLE_APP=com.tencent.weread.eink\n'); [ "$g" = off ] && res ok c2-256mb-off || res bad c2-256mb-off "RETURN_MODE=$g"
g=$(rm_case c3 503056 'SINGLE_APP=com.tencent.weread.eink\nRETURN_MODE=off\n'); [ "$g" = off ] && res ok c3-user-off || res bad c3-user-off "RETURN_MODE=$g"
g=$(rm_case c3b 503056 'SINGLE_APP=com.tencent.weread.eink\nLOWMEM_FREEZE_RETURN=0\n'); [ "$g" = off ] && res ok c3-knob-off || res bad c3-knob-off "RETURN_MODE=$g"
g=$(rm_case c4 503056 'SINGLE_APP=none\n'); [ "$g" = off ] && res ok c4-not-single || res bad c4-not-single "RETURN_MODE=$g"
# 5
T=$(mktemp -d); mkdir -p $T/w $T/cg
echo 0 > $T/cg/memory.swappiness
out=$(T=$T REPO_DIR=$REPO_DIR sh -c '
    W=$T/w; MEMKEEP_CG=$T/cg; t() { :; }
    . "$REPO_DIR/host/boot/lib/freeze.sh"
    fz_mem_park; a=$(cat $T/cg/memory.swappiness)
    fz_mem_park; b=$(cat $T/w/vdkeep.swp)            # 第二次 park 不能把 100 记成原值
    fz_mem_unpark; c=$(cat $T/cg/memory.swappiness)
    fz_mem_unpark; d=$(cat $T/cg/memory.swappiness)
    MEMKEEP_CG=$T/none; fz_mem_park; e=$?; [ -f $T/w/vdkeep.swp ] && e=bad
    echo "$a $b $c $d $e"')
rm -rf "$T"
[ "$out" = "100 0 0 0 0" ] && res ok c5-park || res bad c5-park "$out"
echo "=== freeze_return_test: PASS=$PASS FAIL=$FAIL ==="
[ $FAIL = 0 ]
