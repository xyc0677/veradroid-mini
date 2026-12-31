#!/bin/sh
# KINDLE_UI=park（perf/kui-freeze）：低内存机型回 Kindle 不再冷启动 Java 框架。
#  1. kindle_ui_mode：低内存 + 内存 > 350 MB + 有 memory cgroup -> park；256 MB、KUI_PARK=0、没有 memory cgroup -> stop（以前的做法）；
#     KINDLE_UI=stop 照旧 stop；KINDLE_UI=park 在 256 MB 上退回 stop；不是低内存 -> freeze 不变
#  2. fw_services：park 不停书库程序（kppmainapp）也不停框架
#  3. kui_park_enter / kui_park_squeeze / kui_unpark：进组、swappiness 100、oom_kill_disable、软上限 0；挤压后上限撤掉（-1）；
#     出组把进程挪回根组（假 cgroup 是普通文件，每次写覆盖，只看最后一个）；RETURN_MODE 只在 stop 时强制完全退出
# 不用机器：cgroup 是普通目录，pidof 等打桩。用法：sh tests/kui_park_test.sh   全过返回 0
cd "$(dirname "$0")/.." || exit 2
PASS=0; FAIL=0
res() { if [ "$1" = ok ]; then PASS=$((PASS + 1)); echo "PASS $2"; else FAIL=$((FAIL + 1)); echo "FAIL $2: $3"; fi; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
mkcg() { rm -rf $T/cg; mkdir -p $T/cg; for f in memory.swappiness cgroup.procs; do : > $T/cg/$f; done; }
for L in ${KUI_DIRS:-host/boot/lib}; do
    for f in settings framework; do sh -n $L/$f.sh || res bad "$L syntax $f"; done
    mode() { # 内存kB 额外设置
        printf 'MemTotal:       %s kB\n' "$1" > $T/meminfo
        L=$L T=$T EXTRA="$2" sh -c '
            W=$T/w SYS=$T/sys VD=$T/vd LOG=/dev/null VD_MEMINFO=$T/meminfo KUI_CG_ROOT=$T/cg
            . $L/settings.sh; t() { :; }
            LOWMEM=on; KINDLE_UI=auto; KUI_PARK=1; SINGLE_APP=none
            eval "$EXTRA"
            kindle_ui_mode' 2>/dev/null
    }
    mkcg
    g=$(mode 503056 ''); [ "$g" = park ] && res ok "$L 512mb-park" || res bad "$L 512mb-park" "$g"
    g=$(mode 245000 ''); [ "$g" = stop ] && res ok "$L 256mb-stop" || res bad "$L 256mb-stop" "$g"
    g=$(mode 503056 'KUI_PARK=0'); [ "$g" = stop ] && res ok "$L knob-off-stop" || res bad "$L knob-off-stop" "$g"
    g=$(mode 503056 'KINDLE_UI=stop'); [ "$g" = stop ] && res ok "$L explicit-stop" || res bad "$L explicit-stop" "$g"
    g=$(mode 245000 'KINDLE_UI=park'); [ "$g" = stop ] && res ok "$L park-256mb-stop" || res bad "$L park-256mb-stop" "$g"
    g=$(mode 503056 'LOWMEM=off; SINGLE_APP=none'); [ "$g" = freeze ] && res ok "$L highmem-freeze" || res bad "$L highmem-freeze" "$g"
    rm -rf $T/cg
    g=$(mode 503056 ''); [ "$g" = stop ] && res ok "$L no-memcg-stop" || res bad "$L no-memcg-stop" "$g"
    # 2 + 3
    mkcg; mkdir -p $T/cg/vdkui; rm -rf $T/w; mkdir -p $T/w/fw
    for f in memory.move_charge_at_immigrate memory.swappiness memory.oom_control memory.soft_limit_in_bytes memory.limit_in_bytes cgroup.procs; do : > $T/cg/vdkui/$f; done
    echo 4096000 > $T/cg/vdkui/memory.usage_in_bytes
    out=$(L=$L T=$T sh -c '
        W=$T/w VD=$T/vd SYS=$T/sys LOG=/dev/null KUI_CG_ROOT=$T/cg KUI_PARK_WAIT=0
        . $L/framework.sh
        t() { :; }; lowmem() { return 0; }; kindle_ui_mode() { echo park; }
        pidof() { case "$1" in cvm) echo 101 ;; KPPMainApp) echo 102 ;; pillowd) echo 103 ;; esac; }
        fw_services; case " $FW_SERVICES " in *" kppmainapp "*|*" framework "*) echo "svc-bad:$FW_SERVICES" ;; *) echo svc-ok ;; esac
        kui_park_enter
        echo "swp=$(cat $KUI_CG/memory.swappiness) oom=$(cat $KUI_CG/memory.oom_control) soft=$(cat $KUI_CG/memory.soft_limit_in_bytes) procs=$(tr "\n" , < $KUI_CG/cgroup.procs | sed "s/,$//") parked=$(cut -d" " -f1 $FWD/parked | tr "\n" ,)"
        kui_park_squeeze
        echo "limit=$(cat $KUI_CG/memory.limit_in_bytes) softkeep=$(cat $KUI_CG/memory.soft_limit_in_bytes)"
        kui_unpark
        echo "root=$(tr "\n" , < $T/cg/cgroup.procs | sed "s/,$//") parkedfile=$([ -f $FWD/parked ] && echo left || echo gone) group=$([ -d $KUI_CG ] && echo kept || echo removed)"
        # 第二轮：组还在，直接复用（不 rmdir / mkdir），进出照常
        : > $KUI_CG/cgroup.procs; echo 999 > $KUI_CG/memory.limit_in_bytes; echo 60 > $T/cg/memory.swappiness
        kui_park_enter; echo "again-procs=$(tr "\n" , < $KUI_CG/cgroup.procs | sed "s/,$//")"
        kui_unpark; echo "again-root=$(tr "\n" , < $T/cg/cgroup.procs | sed "s/,$//") again-limit=$(cat $KUI_CG/memory.limit_in_bytes) again-group=$([ -d $KUI_CG ] && echo kept || echo removed) again-swp=$(cat $KUI_CG/memory.swappiness) again-soft=$(cat $KUI_CG/memory.soft_limit_in_bytes)"
    ' 2>&1)
    case "$out" in *svc-ok*) res ok "$L park-services" ;; *) res bad "$L park-services" "$out" ;; esac
    case "$out" in *"swp=100 oom=1 soft=0 procs=103 parked=cvm,KPPMainApp,pillowd,"*) res ok "$L park-enter" ;; *) res bad "$L park-enter" "$out" ;; esac
    case "$out" in *"limit=-1"*) res ok "$L squeeze-lifts-limit" ;; *) res bad "$L squeeze-lifts-limit" "$out" ;; esac
    # #772：框架还在跑，软上限不能是 0（4.1 内核会把它回收到几百 KB，反复换页）
    case "$out" in *"softkeep=25165824"*) res ok "$L squeeze-keeps-working-set" ;; *) res bad "$L squeeze-keeps-working-set" "$out" ;; esac
    case "$out" in *"root=103 parkedfile=gone"*) res ok "$L unpark" ;; *) res bad "$L unpark" "$out" ;; esac
    # fix/park-soak：出组不删组（4.9 内核删掉的组被框架的 slab 对象钉着变僵尸，每轮多一个），第二轮复用同一个组
    case "$out" in *"group=kept"*) res ok "$L unpark-keeps-group" ;; *) res bad "$L unpark-keeps-group" "$out" ;; esac
    case "$out" in *"again-procs=103"*"again-root=103 again-limit=-1 again-group=kept"*) res ok "$L park-reuses-group" ;; *) res bad "$L park-reuses-group" "$out" ;; esac
    # 组留着时把“先回收我”撤掉：swappiness 跟根组、软上限 -1（下次进组再设成 100 / 0，见上面 park-reuses-group 的 procs）
    case "$out" in *"again-swp=60 again-soft=-1"*) res ok "$L unpark-resets-reclaim-bias" ;; *) res bad "$L unpark-resets-reclaim-bias" "$out" ;; esac
    grep -q 'rmdir "$_kc"' $L/framework.sh && res bad "$L no-rmdir" "kui_unpark still removes the group" || res ok "$L no-rmdir"
    # RETURN_MODE：只有 stop（且不是 Mini 冻结返回）强制完全退出，park 不强制
    grep -q '\[ "$(kindle_ui_mode)" = stop \] && ! mini_freeze_return_ok && RETURN_MODE=off' $L/settings.sh && res ok "$L return-mode-forced-only-for-stop" || res bad "$L return-mode-forced-only-for-stop" "line changed"
    # Mini 单应用 512 MB（<= 600 MB 那一支）也取 park；256 MB 单应用照旧 stop
    g=$(mode 503056 'LOWMEM=off; SINGLE_APP=com.tencent.weread.eink'); [ "$g" = park ] && res ok "$L single-app-512-park" || res bad "$L single-app-512-park" "$g"
    g=$(mode 245000 'LOWMEM=off; SINGLE_APP=com.tencent.weread.eink'); [ "$g" = stop ] && res ok "$L single-app-256-stop" || res bad "$L single-app-256-stop" "$g"
done
echo "=== kui_park_test: PASS=$PASS FAIL=$FAIL ==="
[ $FAIL = 0 ]
