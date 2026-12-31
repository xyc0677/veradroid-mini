#!/bin/sh
# S2/S3（同完整版）：没有 PID 命名空间的 512 MB 机型返回 Kindle 一律完全退出，每次再进入都是冷启动。冷启动时触摸前端先起着，
# 等它建好虚拟设备的那一段放到容器启动前（input_touch_wait），中间的时区 / zram / 预读照常做。
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
v=host/boot/veradroid.sh; i=host/boot/lib/input.sh
sh -n $v && sh -n $i || fail syntax
grep -q '^input_touch_wait()' $i || fail "input_touch_wait missing"
awk '/^INPUT_DEFER_WAIT=1/ { d = 1 } d && /^input_start \|\|/ { s = 1 } s && /^INPUT_DEFER_WAIT=$/ { print "ok"; exit }' $v | grep -qx ok || fail "cold start does not defer the touch frontend wait"
awk '/input_touch_wait/ && /INPUT_WAIT_PENDING/ { w = NR } /^container_start \|\|/ { print (w && w < NR) ? "ok" : "late"; exit }' $v | grep -qx ok || fail "input_touch_wait not done before container_start"
( W=$T/w; X=$W/kfb; VD=$T/vd; mkdir -p $W $X/ctl $VD/bin; LOG=$T/log
  printf '#!/bin/sh\nexit 0\n' > $VD/bin/veradroid-input; chmod +x $VD/bin/veradroid-input
  t() { echo "$*" >> $LOG; }
  . $i
  input_find() { echo /dev/input/event1; }; input_find_stylus() { :; }; input_find_accel() { :; }; gestures_write() { :; }
  rot_deg() { echo 0; }; rot_args() { :; }; touch_mt_proto() { echo B; }; input_cpufreq_arg() { :; }; chmod() { :; }; ln() { :; }; mknod() { :; }; usleep() { :; }; alive() { return 1; }
  echo 0 > $T/n; input_sysname() { n=$(($(cat $T/n) + 1)); echo $n > $T/n; [ $n -gt 4 ] && { case "$1" in veradroid-touch) echo event7 ;; *) echo event8 ;; esac; }; }
  INPUT_DEFER_WAIT=1; input_touch_start || exit 3
  [ "$INPUT_WAIT_PENDING" = 1 ] && [ -z "$KFB_TOUCH" ] || exit 4
  [ "$(cat $T/n)" = 0 ] || exit 5
  INPUT_DEFER_WAIT=; input_touch_wait
  [ "$KFB_TOUCH" = /dev/input/event7 ] && [ "$KFB_KEYS_VIRT" = /dev/input/event8 ] && [ -z "$INPUT_WAIT_PENDING" ] || exit 6
  unset KFB_TOUCH; echo 0 > $T/n; input_touch_start && [ "$KFB_TOUCH" = /dev/input/event7 ] || exit 7
) || fail "deferred touch frontend wait broken (step $?)"
echo "PASS reenter_cold_fast (mini)"
