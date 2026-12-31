#!/bin/sh
# 截图（#753）：安卓 screencap 只出 0 字节，改成宿主抓帧 → Mini 桌面组件压 PNG → 放进 Kindle 的 screenshots。
cd "$(dirname "$0")/.." || exit 1
C=host/boot/lib/cmd.sh; fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
sed -n '/^shot_frame()/,/^}/p; /^shot_done()/p; /^shot_take()/,/^}/p' $C > $T/f.sh; [ -s $T/f.sh ] || bad "functions not found"
setup() { rm -rf $T/r; mkdir -p $T/r/fb $T/r/x/ctl $T/r/w $T/r/sys/data/data/com.veradroid.mini/files; echo 8 > $T/r/fb/bits_per_pixel; echo 6 > $T/r/fb/stride; echo 0,2 > $T/r/fb/pan; echo "U:4x2p-0" > $T/r/fb/modes; printf 'xxxxxxxxxxxxABCD..EFGH..' > $T/r/dev; }
run() { X=$T/r/x W=$T/r/w SYS=$T/r/sys FB=$T/r/fb FB_DEV=$T/r/dev SHOT_DIR=$1 sh -c 't() { echo "$*" >> "$W/log"; }; chown() { :; }; usleep() { sleep 0.02; }; . "$1"; shot_take' x $T/f.sh; }
app() { ( i=0; while [ ! -f $T/r/x/ctl/shot.raw ] && [ $i -lt 100 ]; do sleep 0.02; i=$((i+1)); done; cp $T/r/x/ctl/shot.raw $T/r/raw; stat -c %a $T/r/x/ctl/shot.raw > $T/r/mode; echo PNG > $T/r/sys/data/data/com.veradroid.mini/files/shot.png ) & }
setup; app; run $T/r/out; wait
[ "$(head -1 $T/r/raw)" = "fb 4 2 6" ] && [ "$(tail -n +2 $T/r/raw)" = "ABCD..EFGH.." ] && ok "frame: header + visible page (pan offset)" || bad "frame content"
[ "$(cat $T/r/mode)" = 400 ] && ok "raw frame readable by the Mini app only" || bad "raw frame mode $(cat $T/r/mode)"
[ "$(cat $T/r/out/screen-*.png)" = PNG ] && [ "$(cat $T/r/x/ctl/shot.done)" = ok ] && ok "saved to screenshots, app told" || bad "not saved"
[ ! -e $T/r/x/ctl/shot.raw ] && [ ! -e $T/r/sys/data/data/com.veradroid.mini/files/shot.png ] && [ ! -d $T/r/w/shot.lock ] && ok "nothing left behind" || bad "leftovers"
setup; run $T/r/out; [ "$(cat $T/r/x/ctl/shot.done)" = fail ] && [ ! -e $T/r/x/ctl/shot.raw ] && [ ! -d $T/r/w/shot.lock ] && ok "app does not answer: fail, cleaned up" || bad "no answer case"
setup; : > $T/r/file; app; run $T/r/file/x; wait; [ "$(cat $T/r/x/ctl/shot.done)" = full ] && ok "cannot write: says so" || bad "cannot write case"
setup; echo 16 > $T/r/fb/bits_per_pixel; run $T/r/out; [ "$(cat $T/r/x/ctl/shot.done)" = fail ] && ok "unknown screen format: fail" || bad "unknown format"
J=android/MiniStub/src/com/veradroid/mini; grep -q 'ShotEncoder.onRaw' $J/PanelTrigger.java && grep -q 'ShotEncoder.onDone' $J/PanelTrigger.java && ok "app watches for frames" || bad "app does not watch"
grep -q 'screencap' $C && ! grep -q '截图（#753）：安卓的 screencap' $C && bad "screencap still used"
[ $fail = 0 ] && echo "screenshot_test: PASS" || { echo "screenshot_test: FAIL"; exit 1; }
