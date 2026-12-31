#!/bin/sh
# 返回 Kindle 时界面先偏在上方、过一会才正常（#496 #657，2026-12-27）：状态栏不再停掉，改成冻住；放开要在窗口管理器之前。
cd "$(dirname "$0")/.." || exit 1
if [ -z "$1" ]; then
    sh "$0" host/boot/lib/framework.sh && echo "kindle_bar_freeze_test: PASS"; exit
fi
F=$1; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; f=0
bad() { echo "FAIL [$F] $*"; f=1; }
sed -n '/^FW_BASE=/p; /^fw_services() {/,/^}/p; /^fw_bar_freeze() {/,/^}/p; /^fw_bar_thaw() {/,/^}/p' $F > $T/f.sh
grep -q fw_bar_thaw $T/f.sh || { bad "functions not found"; exit 1; }
FWD=$T/fw; SYS=$T; W=$T; mkdir -p $FWD; : > $T/bar.conf; FW_BAR_CONF=$T/bar.conf
t() { :; }; vdkaf_bin() { echo /bin/sh; }; vdkaf_id() { echo x; }; lowmem() { [ -n "$LOW" ]; }; kindle_ui_mode() { echo "$M"; }
_fw_tmo() { shift; "$@"; }; start() { echo "start $1" >> $T/did; }
killall() { echo "killall $*" >> $T/did; }; kill() { echo "kill $*" >> $T/did; }
pidof() { [ -n "$BARPID" ] && echo "$BARPID"; }
. $T/f.sh
svc() { case " $FW_SERVICES " in *" statusbar "*) echo 停 ;; *) echo "${FW_BAR:-无}" ;; esac; }
# ---- 书库程序留着：冻；书库程序也停：跟着停；没有这个服务的老固件：什么都不做
LOW=; M=keep; fw_services; [ "$(svc)" = freeze ] || bad "keep: $(svc)"
M=freeze; fw_services; [ "$(svc)" = freeze ] || bad "freeze: $(svc)"
BARPID=77; : > $T/did; : > $FWD/stopped; fw_bar_freeze
grep -q 'kill -STOP 77' $T/did && [ "$(cat $FWD/frozenbar)" = 77 ] || bad "not frozen"
: > $T/did; fw_bar_thaw; wait
grep -q 'CONT JunoStatusBarDriver' $T/did && [ ! -f $FWD/frozenbar ] || bad "not thawed"
grep -q start $T/did && bad "a living bar must not be started again"
# 冻着的时候没了：起一个新的
echo 77 > $FWD/frozenbar; BARPID=; : > $T/did; fw_bar_thaw; wait; grep -q 'start statusbar' $T/did || bad "a bar that died while frozen is not started"
# 本来就没有状态栏（没停也没冻）：不多起
: > $T/did; fw_bar_thaw; wait; [ ! -s $T/did ] || bad "touched a bar we never stopped"
# 低内存：停掉，回来时提前起；框架也停的时候不提前（要跟着界面一起起）
FW_BAR=; fw_bar_freeze; [ ! -f $FWD/frozenbar ] || bad "froze although not asked"
echo statusbar > $FWD/stopped; : > $T/did; fw_bar_thaw; wait; grep -q 'start statusbar' $T/did || bad "stopped bar is not started early"
echo framework >> $FWD/stopped; : > $T/did; fw_bar_thaw; wait; [ ! -s $T/did ] || bad "bar started before the framework"
rm -f $T/bar.conf; M=keep; fw_services; [ "$(svc)" = 无 ] || bad "old firmware: $(svc)"
# ---- 顺序：停在窗口管理器之后，放在它之前；回来后的检查也认得它
n() { grep -n "^    $1" $F | head -1 | cut -d: -f1; }
a=$(n 'killall -STOP awesome'); b=$(n 'fw_bar_freeze'); [ -n "$a" ] && [ -n "$b" ] && [ $b -gt $a ] || bad "freeze order"
a=$(n 'killall -CONT awesome'); b=$(n 'fw_bar_thaw'); [ -n "$a" ] && [ -n "$b" ] && [ $b -lt $a ] || bad "thaw order"
grep -q 'in awesome JunoStatusBarDriver KPPMainApp' $F || bad "the return check does not know the bar"
[ $f = 0 ]
