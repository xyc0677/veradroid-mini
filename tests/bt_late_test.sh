#!/bin/sh
# 晚连上的蓝牙翻页器（#718 #640）：看门狗发现输入设备就起按键桥；关掉桥、冻结着、已经在起时不动；次数有限。
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; f=0
bad() { echo "FAIL $*"; f=1; }
W=$T/w; LOG=$T/log; mkdir -p $W; : > $LOG
G=host/boot/lib/watchdog.sh
sed -n '/^wd_restart_allow() {/,/^}/p' $G > $T/a.sh
{ echo 'late() {'; sed -n '/^    # 晚连上的翻页器（#718/,/^    fi$/p' $G; echo '}'; } > $T/b.sh
grep -q bt_input_present $T/b.sh || bad "block not found"
fis() { _fi=; [ -r "$1" ] && read -r _fi < "$1"; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] && read -r "$1" < "$2"; }
t() { echo "$*" >> $LOG; }
host_oom_protect() { :; }
. $T/a.sh; . $T/b.sh
bt_input_present() { [ -f $T/dev ]; }
bt_late_start() { echo x >> $T/started; }
n() { wait; [ -f $T/started ] && grep -c x $T/started || echo 0; }
late; [ "$(n)" = 0 ] || bad "no device: must not start"
: > $T/dev
for x in frozen saver_frozen idlefz restarting bt.auto bt.pid; do : > $W/$x; late; [ "$(n)" = 0 ] || bad "$x: must not start"; rm -f $W/$x; done
BT_BRIDGE=0; late; [ "$(n)" = 0 ] || bad "BT_BRIDGE=0: must not start"; BT_BRIDGE=
late; wait; [ "$(n)" = 1 ] || bad "device appeared: bridge not started"
late; wait; late; wait; late; wait; late; wait; [ "$(n)" = 3 ] || bad "not limited to 3 per 10 minutes: $(n)"
# 同时进来两次只起一次
sed -n '/^bt_late_start() {/,/^}/p' host/boot/lib/bt.sh > $T/c.sh; . $T/c.sh
alive() { return 1; }; bt_launch() { echo L >> $T/launch; return 1; }
mkdir $W/bt.starting; bt_late_start; [ ! -f $T/launch ] || bad "second start while one is in progress"
rmdir $W/bt.starting; bt_late_start; [ -f $T/launch ] && [ ! -d $W/bt.starting ] || bad "lock left behind after a failed launch"
[ $f = 0 ] && echo "bt_late_test: PASS" || exit 1
