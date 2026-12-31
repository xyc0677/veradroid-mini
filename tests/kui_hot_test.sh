#!/bin/sh
# Kindle 框架（cvm）死循环自救 + 没压下去时补压（lib/kuihot.sh）。用法：sh tests/kui_hot_test.sh   全过返回 0
cd "$(dirname "$0")/.." || exit 2
F=0; ok() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1 得到 [$2] 应为 [$3]"; F=1; fi; }
T=$(mktemp -d) || exit 2; trap 'rm -rf "$T"' EXIT
one=
for B in ${KUI_BOOTS:-host/boot}; do
    L=$B/lib/kuihot.sh; s=$(cksum < $L); [ -z "$one" ] && one=$s; ok "$B 和别的机型是同一份" "$s" "$one"
    ok "$B 接进去了" "$(grep -c 'framework kuihot container' $B/veradroid.sh),$(grep -c 'kui_hot_note "$_bl_l"' $B/lib/energy.sh),$(grep -c '&& kui_park_again' $B/lib/framework.sh),$(grep -c 'hot) kui_hot_stop' $B/framework.sh),$(grep -c '&& fw_fm_reap' $B/lib/framework.sh)" 1,1,1,1,1
done
W=$T/w; FWD=$W/fw; SYS=$T/sys; VD=$T/vd; LOG=$T/log; mkdir -p $FWD $SYS $VD/boot $T/proc/77; . ./$L
t() { echo "$*" >> $T/log; }
# --- 认死循环 ---
echo 'echo called >> '$T/called > $VD/boot/framework.sh
n() { rm -f $T/called; for l in "$@"; do kui_hot_note "$l"; done; wait; [ -f $T/called ] && wc -l < $T/called | tr -d ' ' || echo 0; }
H='1 59 0 run awake=100 busy=61 fl=8 wf=1 top=cvm:93,ent.weread.eink:5'; C='1 59 0 run awake=99 busy=5 fl=8 top=ent.weread.eink:4,vdmemd:1'
ok "没暂停 Kindle：不管" "$(n "$H" "$H")" 0
touch $FWD/paused
ok "只有一行忙：不动" "$(n "$H")" 0; rm -f $FWD/hot.n
ok "忙、闲、忙：不动" "$(n "$H" "$C" "$H")" 0; rm -f $FWD/hot.n
ok "连着两行：停一次，第三行不再叫" "$(n "$H" "$H" "$H")" 1; rm -f $FWD/hot.*
ok "中间夹一行几乎没醒的：不清零" "$(n "$H" '1 47 0 run awake=5 busy=56 top=cvm:5' "$H")" 1; rm -f $FWD/hot.*
ok "忙一阵（31%）不算" "$(n '1 86 0 run awake=82 busy=74 top=cvm:31,KPPMainApp:5' '1 86 0 run awake=82 top=cvm:31')" 0; rm -f $FWD/hot.*
ok "醒一半、醒着时全忙：算" "$(n '1 86 0 run awake=50 top=a:9,cvm:45' '1 86 0 run awake=50 top=cvm:48')" 1; rm -f $FWD/hot.*
ok "名字里带 cvm 的别的进程不算" "$(n '1 86 0 run awake=99 top=xcvm:93' '1 86 0 run awake=99 top=xcvm:93')" 0; rm -f $FWD/hot.*
ok "没有 CPU 那几列的旧行" "$(n '1 100 0 run' '1 100 0 run')" 0
KUI_HOT=0; ok "KUI_HOT=0 关掉" "$(n "$H" "$H")" 0; KUI_HOT=1
# --- 停框架 ---
framework_paused() { [ -f $FWD/paused ]; }; vdkaf_bin() { echo $T/vdkaf; }; vdkaf_id() { echo id1; }
kui_unpark() { rm -f $FWD/parked; echo unpark >> $T/seq; }; fw_unfreeze() { rm -f $FWD/frozen; echo cont >> $T/seq; }
fw_clear_restart_counters() { :; }; vdkaf_start() { echo vdkaf >> $T/seq; }; vdkaf_stop() { echo vdkaf_stop >> $T/seq; }
_fw_tmo() { shift; case "$1" in lipc-get-prop) echo $KAF ;; *) echo "$*" >> $T/seq; [ "$*" = "stop framework" ] && CVM=; : ;; esac; }
pidof() { case "$1" in cvm) [ -n "$CVM" ] && echo 77 ;; KPPMainApp) echo 88 ;; esac; }
usleep() { :; }; sleep() { [ -n "$ONSLEEP" ] && eval "$ONSLEEP"; :; }
touch $T/vdkaf $T/fc; chmod +x $T/vdkaf; KUI_FW_CONF=$T/fc
go() { rm -f $T/seq $FWD/abort; : > $FWD/stopped; echo park > $FWD/mode; touch $FWD/stopdone $FWD/parked $FWD/frozen; CVM=1; kui_hot_stop; }
KAF=1; go
ok "停完是 stop 方式" "$(cat $FWD/mode)" stop
ok "回去时要起的都记下了" "$(tr '\n' ' ' < $FWD/stopped)" "framework kppmainapp "
ok "框架停在 vdkaf 之前" "$(grep -nE '^(stop framework|vdkaf)$' $T/seq | cut -d: -f2 | tr '\n' ' ')" "stop framework vdkaf "
ok "收尾标记" "$([ -f $FWD/stopdone ] && echo 1)" 1
KAF=0; go; ok "vdkaf 顶不上：框架起回来" "$(cat $FWD/mode),$(grep -c '^start framework$' $T/seq),$(cat $SYS/vdkaf.bad)" "stopfail,1,id1"
go; ok "这个固件顶不上过：不动" "$(cat $FWD/mode),$([ -f $T/seq ] && echo 动了)" "park,"; rm -f $SYS/vdkaf.bad
KAF=1; touch $W/frozen $FWD/hot.done; go; ok "正冻着：不动，下次再说" "$(cat $FWD/mode),$([ -f $FWD/hot.done ] && echo 有)" "park,"; rm -f $W/frozen
# --- 残留的指标服务 ---
pidof() { case "$1" in cvm) [ -n "$CVM" ] && echo 77 ;; KPPMainApp) echo 88 ;; fastmetrics) [ -n "$FM" ] && echo 99 ;; esac; }
kill() { echo "kill $*" >> $T/seq; }; _fw_tmo() { echo "fastmetrics $FMS"; }
fm() { : > $T/seq; FM=$1; FMS=$2; fw_fm_reap; grep -c '^kill -9 99$' $T/seq; }
ok "没有残留：不动" "$(fm '' stop/waiting)" 0
ok "任务停了进程还在：结束它" "$(fm 1 stop/waiting)" 1
ok "指标服务正常在跑：绝不碰" "$(fm 1 'start/running, process 5')" 0
unset -f kill
# --- 补压 ---
KUI_CG=$T/cg; mkdir -p $KUI_CG; VD_PROC=$T/proc; CVM=1; kui_kb() { echo $(( $(cat "$1") / 1024 )); }
cpu() { echo "77 (cvm) S 1 1 1 0 -1 0 0 0 0 0 $1 0 0 0 20 0" > $T/proc/77/stat; }
kui_park_squeeze() { SQ=$((SQ + 1)); echo 16777216 > $KUI_CG/memory.usage_in_bytes; }
pk() { rm -f $FWD/abort; echo x > $FWD/parked; SQ=0; TK=0; cpu 0; echo $1 > $KUI_CG/memory.usage_in_bytes; }
pk 16777216; ONSLEEP=; kui_park_again; ok "已经压下去了：不再压" $SQ 0
pk 123000000; kui_park_again; ok "没压下去、闲着：补一次就够" $SQ 1
pk 123000000; ONSLEEP='TK=$((TK + 1)); [ $TK -le 3 ] && cpu $((TK * 1000))'; kui_park_again; ok "忙三轮后闲下来：第四轮压" "$SQ,$TK" 1,4
pk 123000000; ONSLEEP='TK=$((TK + 1)); cpu $((TK * 1000))'; kui_park_again; ok "一直忙：到次数就算了" "$SQ,$TK" 0,10
pk 123000000; ONSLEEP='rm -f $FWD/parked'; kui_park_again; ok "中途回了 Kindle：不压" $SQ 0
pk 123000000; ONSLEEP='echo other > $FWD/again'; kui_park_again; ok "又进来一次：旧的这段退出" $SQ 0
exit $F
