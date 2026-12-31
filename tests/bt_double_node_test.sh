#!/bin/sh
# #743（KS3）：开机头一秒 Android 的 ueventd 还没停，按“新增设备”事件用设备原名建了节点，我们又另起名 event3 建了一个，
# 同一个设备两个节点 → 翻页器按一下 Android 收到两次、一次翻两页。发布以后容器里只能有一个节点指向按键桥。
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
if [ -d host/pw6 ]; then L="host/pw6/boot/lib host/k49/boot/lib host/legacy/boot/lib"; else L=host/boot/lib; fi
for d in $L; do
    f=$d/bt.sh; sh -n $f || fail "$f syntax"
    sed -n '/^# 字符设备节点的设备号/,/^bt_rdev()/p; /^bt_late_start()/,/^}/p' $f > $T/f.sh
    grep -q '^bt_rdev()' $T/f.sh || fail "$f: bt_rdev missing"
    # 用普通文件冒充节点：文件内容 = 设备号
    sed -i.b -e 's#/proc/\$p/root#$T/root#g' -e 's#/sys/class/input/\$btn/dev#$T/dev#' $T/f.sh
    cat > $T/run.sh <<'E'
W=$T/w; X=$W; t() { echo "$*" >> $T/log; }
rd() { eval "$1=1"; }; alive() { return 1; }; pidof() { return 1; }; status_write() { :; }; bt_stop() { echo stop >> $T/log; }
bt_launch() { btn=event8; btm=volume; bts=; return 0; }
stat() { eval "_l=\${$#}"; echo "$_l"; }
chmod() { :; }
mknod() { [ "$RACE" = 1 ] && [ "${3##*/}" = event8 ] && { echo 13:72 > "$3"; RACE=0; return 1; }; echo "$5:$6" > "$3"; }
. $T/f.sh
bt_rdev() { [ -f "$1" ] && cat "$1"; }
bt_late_start
# ueventd 晚到：同名已经有了就建不出第二个
[ -e $T/root/dev/input/event8 ] || { [ "$LATE" = 1 ] && echo 13:72 > $T/root/dev/input/event8; }
echo "nodes=$(grep -lx 13:72 $T/root/dev/input/* | wc -l | tr -d ' ') name=$(cut -d' ' -f2 $W/bt.node)"
E
    for c in plain first race late taken; do
        rm -rf $T/w $T/root $T/log; mkdir -p $T/w $T/root/dev/input $T/root/system; : > $T/root/system/build.prop; echo 13:72 > $T/dev
        for e in 0 1 4; do echo 13:9$e > $T/root/dev/input/event$e; done
        RACE=0 LATE=0; want=event8
        case $c in
            first) echo 13:72 > $T/root/dev/input/event8 ;;
            race) RACE=1 ;;
            late) LATE=1 ;;
            taken) echo 13:99 > $T/root/dev/input/event8; want=event3 ;;
        esac
        out=$(T=$T RACE=$RACE LATE=$LATE sh $T/run.sh 2>&1)
        [ "$out" = "nodes=1 name=$want" ] || fail "$f $c: $out"
    done
    # 设备号换算：真的 /dev/null
    n=$(sh -c "$(sed -n '/^bt_rdev()/p' $f); bt_rdev /dev/null" 2>/dev/null)
    [ "$(uname)" != Linux ] || [ "$n" = 1:3 ] || fail "$f bt_rdev /dev/null = $n"
    grep -q 'pidof servicemanager' $f || fail "$f: does not wait for ueventd to be gone"
done
# bt bridge 1：保存以后要当场起桥（settings_publish 会改掉变量 k，以前这一步因此被跳过，只能等下次开机）
for d in $L; do
    f=$d/bt.sh
    sed -n '/^bt_cmd() {/,/^}/p' $f > $T/c.sh
    out=$(sh -c 'W=$1; SYS=$1; t() { echo "log $*"; }; vd_conf_set() { :; }; settings_publish() { for k in A WEBVIEW; do :; done; }
        alive() { return 1; }; bt_supported() { return 0; }; status_write() { :; }; bt_late_start() { echo started >> $W/st; }; bt_late_bg() { echo auto; }; bt_stop() { echo stopped; }
        . "$2"; rm -f $W/st; LOG=; bt_cmd bridge 1; wait; cat $W/st; bt_cmd bridge 0; bt_cmd bridge auto; bt_cmd map page; echo "$BT_BRIDGE $BT_PT_MAP"' sh $T $T/c.sh 2>&1 | tr '\n' ' ')
    [ "$out" = "log bt: BT_BRIDGE=1 started stopped log bt: BT_BRIDGE=0 auto log bt: BT_BRIDGE=auto log bt: BT_PT_MAP=page auto page " ] || fail "$f bt bridge: $out"
done
echo "bt-double-node-test: OK"
