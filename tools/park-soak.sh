# SPDX-License-Identifier: GPL-3.0-or-later
# 机上压测：N 轮“进 Android（微信读书前台）<-> 回 Kindle”，每轮记进 / 回耗时、MemAvailable / SUnreclaim / SwapFree、
# slab（anon_vma_chain / anon_vma / vm_area_struct）、/proc/cgroups 的 memory 组数（含删掉但还被钉着的僵尸组）、memory cgroup 目录、
# dmesg 里的 OOM / Bad rss / BUG / WARNING。fix/park-soak 用它比较 KINDLE_UI=park 和 KUI_PARK=0（stop）。
# 用法（Kindle 界面在前台时）：sh park-soak.sh <标签> [轮数=12] [每轮 Android 停留秒数=45] > log；输出 S, 行是快照，E, / R, 行是进 / 回耗时
L=$1; N=${2:-12}; ST=${3:-45}
VD=/mnt/base-us/veradroid-mini; LG=/mnt/base-us/system/veradroid-mini/veradroid.log; LG2=/tmp/veradroid-mini-stop.log
CG=/sys/fs/cgroup/memory
up() { cut -d' ' -f1 /proc/uptime; }
dt() { awk -v a=$1 -v b=${2:-0} 'BEGIN{if(b)printf "%.1f",b-a; else print "NA"}'; }
slab() { awk -v n=$1 '$1==n{print $2; f=1}END{if(!f)print "NA"}' /proc/slabinfo; }
mi() { awk -v k="$1:" '$1==k{print int($2/1024); exit}' /proc/meminfo; }
nmemcg() { awk '$1=="memory"{print $3}' /proc/cgroups; }
cgdirs() { d=$(cd $CG 2>/dev/null && for x in *; do [ -d "$x" ] && printf '%s;' "$x"; done); echo "${d:-none}"; }
dmc() { dmesg | grep -cE "$1"; }
# 每个 vdkui 组（活的 + 删了还被钉着的）在 /sys/kernel/slab/*/cgroup/ 下的 slab 副本：组数 / 副本数
kc() { ls -d /sys/kernel/slab/*/cgroup/* 2>/dev/null | grep ":vdkui)" > /tmp/.kc; echo "$(sed 's/.*(\([0-9]*\):vdkui)/\1/' /tmp/.kc | sort -u | wc -l)/$(wc -l < /tmp/.kc)"; }
snap() { # round phase
    echo "S,$L,$1,$2,$(up),avail=$(mi MemAvailable),sunrecl=$(mi SUnreclaim),swapfree=$(mi SwapFree),swaptotal=$(mi SwapTotal),avc=$(slab anon_vma_chain),av=$(slab anon_vma),vma=$(slab vm_area_struct),memcg=$(nmemcg),kuics=$(kc),cg=$(cgdirs),oom=$(dmc 'invoked oom-killer|Out of memory|Killed process'),badrss=$(dmc 'Bad rss'),bug=$(dmc 'BUG:|kernel BUG|Bad page|list_del corruption'),warn=$(dmc 'WARNING: CPU|cut here'),fwmode=$(cat /dev/shm/veradroid-mini/fw/mode 2>/dev/null),cvm=$(pidof cvm)"
}
snap 0 start
r=1
while [ $r -le $N ]; do
    [ -f /tmp/soak.stop ] && break
    n0=$(wc -l < $LG)
    T0=$(up)
    ( cd / && VD_NO_DIAG_UPLOAD=1 VD_EXPERIMENTAL=1 setsid sh $VD/boot/veradroid.sh </dev/null >/dev/null 2>&1 & )
    g=; i=0
    while [ $i -lt 800 ]; do
        tail -n +$((n0+1)) $LG | grep -q -e "] thawed$" -e "] started$" && { g=$(up); break; }
        usleep 250000; i=$((i+1))
    done
    sh $VD/boot/ashell.sh "monkey -p com.tencent.weread.eink -c android.intent.category.LAUNCHER 1" >/dev/null 2>&1
    gw=$(up)
    # 等 park 挤压完成（stop 模式没有这行，就等满 ST）
    i=0; while [ $i -lt $ST ]; do tail -n +$((n0+1)) $LG | grep -q "fw: park: squeezed" && [ $i -ge 20 ] && break; sleep 1; i=$((i+1)); done
    sq=$(tail -n +$((n0+1)) $LG | grep "fw: park: squeezed" | tail -1 | sed 's/.*squeezed //' | tr ',' ';')
    echo "E,$L,$r,enter=$(dt $T0 $g)s,squeeze=${sq:-none}"
    snap $r android
    n1=$(wc -l < $LG); n2=$(cat $LG2 2>/dev/null | wc -l)
    T0=$(up)
    ( sh $VD/boot/action.sh eb kindle >/dev/null 2>&1 & )
    g1=; g2=; i=0
    while [ $i -lt 1600 ]; do
        now=$(up)
        if [ -z "$g1" ]; then
            kp=$(pidof KPPMainApp | cut -d' ' -f1)
            if [ -n "$kp" ] && [ "$(awk '{print $3}' /proc/$kp/stat 2>/dev/null)" != T ] && lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw go; then g1=$now; fi
        fi
        if [ -z "$g2" ] && { tail -n +$((n1+1)) $LG 2>/dev/null; tail -n +$((n2+1)) $LG2 2>/dev/null; } | grep -q -e "kindle ui resumed"; then g2=$now; fi
        [ -n "$g1" ] && [ -n "$g2" ] && break
        usleep 250000; i=$((i+1))
    done
    echo "R,$L,$r,kpp_ready=$(dt $T0 $g1)s,ui_resumed=$(dt $T0 $g2)s"
    sleep 20
    snap $r kindle
    r=$((r+1))
done
echo "DMESG_TAIL"; dmesg | grep -E "Bad rss|BUG:|kernel BUG|Bad page|WARNING: CPU|oom-killer|Killed process" | tail -30
echo "SOAK_DONE $L"
