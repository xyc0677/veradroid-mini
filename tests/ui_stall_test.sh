#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# UI_STALL（memkeep.sh ui_stall_watch，#660）：画面整体停住时存现场、重启安卓界面。假的 dropbox / proc 喂进去，
# 验证三个条件（输入超时的 ANR、用户在点屏幕、surfaceflinger 不动）缺一个都不动手，小内存机型只存不重启，次数和间隔。
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL${US_BB:+ (busybox)}: $*"; cat "$T/tlog" 2>/dev/null; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
grep -q 'ui_stall_watch "${_us_up%%.\*}"' host/boot/lib/watchdog.sh || fail "watchdog.sh does not call ui_stall_watch"
grep -q 'ui-stall.txt' host/boot/lib/mini-diag.sh || fail "mini-diag.sh does not copy uistall.txt"
sed -n '/^# ---- 画面整体停住时自己恢复/,$p' host/boot/lib/memkeep.sh > "$T/us.sh"
grep -q '^ui_stall_watch()' "$T/us.sh" || fail "block not found"
W=$T/w; SYS=$T/sys; US_PROC=$T/proc; D=$SYS/data/system/dropbox
mkdir -p "$W" "$D" "$US_PROC/77/task/77"; : > "$W/booted"
NOW=1800000000; LOW=1; KILLED=; IN=0
t() { echo "T $*" >> "$T/tlog"; }
date() { case "$1" in +%s) echo $NOW ;; *) echo d ;; esac; }
stat() { echo $IN; }
pidof() { case "$1" in surfaceflinger) echo 77 ;; com.*) echo 88 ;; esac; }
mkdir -p "$US_PROC/88"; WCH=SyS_epoll_wait; SYSC=
app() { [ -n "$WCH" ] && echo "$WCH" > "$US_PROC/88/wchan" || rm -f "$US_PROC/88/wchan"; [ -n "$SYSC" ] && echo "$SYSC 0x1" > "$US_PROC/88/syscall" || rm -f "$US_PROC/88/syscall"; }
adb_sh_t() { echo "A $2" >> "$T/adb"; echo out; }
lowmem() { return $LOW; }
kill() { KILLED="$KILLED$*;"; }
ST=1000; SI=500; IDLE=90   # 整机 CPU：每轮加 2000 个滴答，其中 IDLE% 是闲的
load() { ST=$((ST + 2000)); SI=$((SI + 20 * IDLE)); echo "cpu $((ST - SI)) 0 0 $SI 0 0 0 0 0 0" > "$US_PROC/stat"; }
cpu() { echo "77 (surface flinger) S 1 1 0 0 -1 0 0 0 0 0 $1 0 0 0 20 0 1 0" > "$US_PROC/77/stat"; }
anr() { # <包> <秒> [原因]
    echo "Process: $1
Subject: ${3:-Input dispatching timed out (Waiting to send non-key event)}" | gzip -c > "$D/data_app_anr@${2}123.txt.gz"
    touch -t 203001010000 "$D"   # 目录比标记新（标记在下一轮被重新写，时间是现在）
}
again() { touch -t 200001010000 "$D"; }
tick() { load; app; NOW=$((NOW + 20)); UP=$((UP + 20)); ui_stall_watch $UP; }
reset() { rm -rf "$D"/* "$W"/uistall.*; : > "$T/tlog"; : > "$T/adb"; KILLED=; us_anr=; us_app=; us_two=0; us_n=0; us_pid=; us_done=; us_cnt=0; us_st=; us_last=; again; cpu 100; tick; }
UP=1000; . "$T/us.sh"

# 1. 一个应用超时、用户一直在点、画面不动：第三轮（基准 + 2 轮）动手
reset; anr com.a $((NOW + 5)); IN=$((NOW + 19)); tick; again
[ -z "$KILLED" ] || fail "restarted on the first round"
IN=$((NOW + 15)); tick; [ -z "$KILLED" ] || fail "restarted after one idle round"
IN=$((NOW + 15)); tick; [ "$KILLED" = "-9 77;" ] || fail "not restarted: $KILLED"
[ -s "$W/uistall.txt" ] && grep -q 'last ANR: com.a' "$W/uistall.txt" || fail "state not saved"
# 2. 十分钟内不再来；过了可以
n=$NOW; anr com.a $((NOW + 1)); for i in 1 2 3 4; do IN=$((NOW + 15)); tick; again; done
[ "$KILLED" = "-9 77;" ] || fail "restarted again within 10 minutes"
# 3. 两个应用先后超时：一轮就够
reset; anr com.a $((NOW + 2)); anr com.b $((NOW + 12)); IN=$((NOW + 19)); tick; again; IN=$((NOW + 15)); tick
[ "$KILLED" = "-9 77;" ] || fail "two apps: not restarted"
# 4. 画面在动 / 没人点 / 不是输入超时 / ANR 太早：都不动手
reset; anr com.a $((NOW + 5)); for i in 1 2 3 4 5; do IN=$((NOW + 15)); cpu $((100 + i * 5)); tick; again; done; [ -z "$KILLED" ] || fail "restarted while drawing"
reset; anr com.a $((NOW + 5)); IN=$((NOW + 1)); for i in 1 2 3 4 5; do tick; again; done; [ -z "$KILLED" ] || fail "restarted without touches"
reset; anr com.a $((NOW + 5)) "executing service com.a/.S"; for i in 1 2 3 4; do IN=$((NOW + 15)); tick; again; done; [ -z "$KILLED" ] || fail "restarted for a service ANR"
reset; anr com.a $((NOW + 5)); IN=0; tick; again; NOW=$((NOW + 300)); for i in 1 2 3; do IN=$((NOW + 15)); tick; done; [ -z "$KILLED" ] || fail "restarted for an old ANR"
# 5. 开机前留下的旧记录不算
reset; rm -f "$W/uistall.seen"; us_last=; anr com.a $((NOW - 30)); for i in 1 2 3 4; do IN=$((NOW + 15)); tick; done; [ -z "$KILLED" ] || fail "old records counted"
# 6. 小内存机型：CPU 闲着要 3 轮才重启；忙着换页只存现场；关掉开关：什么都不做
LOW=0; reset; anr com.a $((NOW + 5)); for i in 1 2 3; do IN=$((NOW + 15)); tick; again; done
[ -z "$KILLED" ] || fail "lowmem: restarted after two rounds"
IN=$((NOW + 15)); tick; [ "$KILLED" = "-9 77;" ] || fail "lowmem idle: not restarted"
IDLE=20; reset; anr com.a $((NOW + 5)); for i in 1 2 3 4; do IN=$((NOW + 15)); tick; again; done
[ -z "$KILLED" ] && [ -s "$W/uistall.txt" ] || fail "lowmem busy: killed=$KILLED"
IDLE=90
LOW=1
# 7. 应用自己卡住（主线程不在等事件）：不动；没有 wchan 的内核看系统调用号
stall() { reset; anr com.a $((NOW + 5)); for i in 1 2 3 4; do IN=$((NOW + 15)); tick; again; done; }
WCH=futex_wait_queue_me; stall; [ -z "$KILLED" ] || fail "app stuck on a lock: restarted the whole UI"
WCH=; stall; [ -z "$KILLED" ] || fail "state unknown: restarted"
WCH=0; SYSC=240; stall; [ -z "$KILLED" ] || fail "futex by syscall number: restarted"
WCH=0; SYSC=252; stall; [ "$KILLED" = "-9 77;" ] || fail "epoll by syscall number (wchan 0): not restarted"
WCH=; SYSC=346; stall; [ "$KILLED" = "-9 77;" ] || fail "epoll by syscall number (no wchan): not restarted"
WCH=; SYSC="0 0x1c 0xbeaddd98 0x10 0xfc0"; stall; [ "$KILLED" = "-9 77;" ] || fail "restarted epoll wait: not restarted"
WCH=; SYSC="0 0xb6f0 0x80 0x2 0x0"; stall; [ -z "$KILLED" ] || fail "restarted futex wait: restarted the whole UI"
WCH=ep_poll; SYSC=
LOW=1; UI_STALL=0; reset; anr com.a $((NOW + 5)); for i in 1 2 3; do IN=$((NOW + 15)); tick; again; done; [ -z "$KILLED" ] && [ ! -s "$W/uistall.txt" ] || fail "UI_STALL=0 ignored"
unset UI_STALL
[ -n "$US_BB" ] || ! command -v busybox >/dev/null 2>&1 || US_BB=1 busybox ash "$0" || exit 1
echo "ui_stall_test: ok${US_BB:+ (busybox)}"
