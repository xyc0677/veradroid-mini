#!/bin/sh
# 内核主动整理内存（compaction_proactiveness）：开着安卓时关掉，退出时还原成机器原来的值；没有这个参数的老内核不受影响
set -u
cd "$(dirname "$0")/.." || exit 1
bad=0; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for l in mini; do
    mkdir -p "$T/$l/w" "$T/$l/vm"
    { sed -n '/^vm_tune_on() {/,/^}/p;/^vm_tune_restore() {/,/^}/p' host/boot/lib/memory.sh | sed "s#/proc/sys/vm#$T/$l/vm#g;s#/proc/sys/kernel#$T/$l/none#g;s#/sys/block#$T/$l/none#g"; } > "$T/$l/f.sh"
    grep -q proc/sys/vm "$T/$l/f.sh" && { echo "FAIL $l 替换路径没生效"; bad=1; continue; }
    echo 20 > "$T/$l/vm/compaction_proactiveness"; echo 3 > "$T/$l/vm/page-cluster"
    r=$(W="$T/$l/w"; . "$T/$l/f.sh"; vm_tune_on; vm_tune_on; a=$(cat "$T/$l/vm/compaction_proactiveness"); vm_tune_restore; echo "$a $(cat "$T/$l/vm/compaction_proactiveness") $(cat "$T/$l/vm/page-cluster")")
    [ "$r" = "0 20 3" ] && echo "ok $l 开着时关、退出时还原" || { echo "FAIL $l：$r"; bad=1; }
    rm -f "$T/$l/vm/compaction_proactiveness"
    (W="$T/$l/w"; . "$T/$l/f.sh"; vm_tune_on; vm_tune_restore)
    [ ! -e "$T/$l/vm/compaction_proactiveness" ] && [ ! -e "$T/$l/w/vm.compaction_proactiveness.orig" ] && echo "ok $l 没有这个参数时跳过" || { echo "FAIL $l 老内核"; bad=1; }
done
[ $bad = 0 ] && echo "vm-compaction-test: PASS" || { echo "vm-compaction-test: FAIL"; exit 1; }
