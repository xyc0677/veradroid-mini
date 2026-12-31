#!/bin/sh
# #417（同完整版 #403）：书库入口快速恢复（命令监听里 fork 出来调 vd_resume）不能画开机画面。
# 命令监听 / 看门狗是冷启动的 veradroid.sh 起的子 shell，会继承冷启动设的 FRAMEWORK_AFTER_SAVE（splash_bg / splash_begin）；
# 解冻路径的 framework_stop 一调它，FBInk 就在解冻的整屏闪刷之后把开机画面写进 fb0，显示桥只按差异局部刷新，画面一直是开机画面。
#  1 解冻块里 framework_stop 之前把 FRAMEWORK_AFTER_SAVE 清空
#  2 冷启动的 framework_stop 之后马上清空（在 start_helpers 起命令监听之前）
#  3 照解冻块的写法在“继承了冷启动变量”的子 shell 里跑一遍：framework_stop 不会去调开机画面
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
for m in mini; do
    v=host/boot/veradroid.sh
    sh -n $v || fail "syntax $v"
    blk=$(awk '/^    if \[ -f \$W\/frozen \]; then/ { p = 1 } p { print } p && /t "thawed"/ { exit }' $v)
    [ -n "$blk" ] || fail "$v: thaw block not found"
    echo "$blk" | awk '/^        FRAMEWORK_AFTER_SAVE=$/ { a = NR } /^        framework_stop($|;)/ && !b { b = NR } END { exit !(a && b && a < b) }' \
        || fail "$v: thaw does not clear FRAMEWORK_AFTER_SAVE before framework_stop"
    awk '/^FRAMEWORK_AFTER_SAVE=.splash/ { s = NR } s && !f && /^framework_stop \|\|/ { f = NR } f && !c && /^FRAMEWORK_AFTER_SAVE= / { c = NR }
         /^start_helpers$/ { h = NR } END { exit !(s && f && c && h && s < f && f < c && c <= f + 2 && c < h) }' $v \
        || fail "$v: cold start does not clear FRAMEWORK_AFTER_SAVE right after framework_stop (before start_helpers)"
    # 3：模拟“冷启动 -> 起监听 -> 监听里快速恢复”
    T=$(mktemp -d) || exit 2
    thaw_clear=$(echo "$blk" | grep -m1 '^        FRAMEWORK_AFTER_SAVE=$')
    cold=$(grep -m1 "^FRAMEWORK_AFTER_SAVE=.splash" $v)
    cold_clear=$(grep -m1 '^FRAMEWORK_AFTER_SAVE= ' $v)
    sh -c "
splash_bg() { echo splash >> $T/drawn; }; splash_begin() { echo splash >> $T/drawn; }
framework_stop() { [ -n \"\$FRAMEWORK_AFTER_SAVE\" ] && \$FRAMEWORK_AFTER_SAVE; return 0; }
$cold
framework_stop
[ -s $T/drawn ] || exit 3          # 冷启动照旧画开机画面
: > $T/drawn
$cold_clear
( $thaw_clear
  framework_stop ) &
wait
[ -s $T/drawn ] && exit 4
# 只靠解冻块里那一行也够（老版本起的监听还带着变量）
FRAMEWORK_AFTER_SAVE='splash_bg x 3'
( $thaw_clear
  framework_stop ) &
wait
[ -s $T/drawn ] && exit 5
exit 0"; rc=$?
    rm -rf "$T"
    [ $rc = 0 ] || fail "$v: simulated fast thaw rc=$rc (3 = cold start no splash, 4/5 = thaw drew the splash)"
    echo "ok $m"
done
echo "PASS thaw-no-splash"
