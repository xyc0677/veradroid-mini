#!/bin/sh
# 系统盘剩余空间的检查（storage.sh st_auto_tick）每 3 轮看一次，快到自动扩容的线时每轮都看。
# 走查 12-25 Mini 按函数的表：以前每轮两次 df | awk 加一次 grep，占看门狗进程的 7%。
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
run() { # run <剩余 MB> [ST_CHECK_EVERY] -> 6 轮里每一轮跑了几次 df
    rm -rf $T/w $T/sys; mkdir -p $T/w/kfb $T/sys; : > $T/img; : > $T/df.calls
    FREE=$1 EV=${2-} W=$T/w X=$T/w/kfb SYS=$T/sys SYSTEM_IMG=$T/img VD=$T/vd sh -c '
        . host/boot/lib/storage.sh 2>/dev/null
        [ -n "$EV" ] && ST_CHECK_EVERY=$EV
        t() { :; }; st_log() { :; }; st_notify() { :; }; st_tool() { return 1; }
        df() { echo x >> '"$T"'/df.calls; echo "Filesystem 1024-blocks Used Available Capacity Mounted"; echo "/dev/loop1 4000000 1 $((FREE * 1024)) 1% /x"; }
        prev=0; out=
        for i in 1 2 3 4 5 6; do st_auto_tick; n=$(wc -l < '"$T"'/df.calls | tr -d " "); out="$out $((n - prev))"; prev=$n; done
        echo "${out# }"' 2>/dev/null
}
o=$(run 900);   [ "$o" = "1 0 0 1 0 0" ] || { echo "FAIL 空间充足时应当每 3 轮看一次（这里没带上 sysgrow.sh 的那一回，所以每次一回 df）：$o"; fail=1; }
o=$(run 350);   [ "$o" = "1 1 1 1 1 1" ] || { echo "FAIL 快到自动扩容的线（不到 400 MB）时应当每轮都看：$o"; fail=1; }
o=$(run 900 1); [ "$o" = "1 1 1 1 1 1" ] || { echo "FAIL ST_CHECK_EVERY=1 应当每轮都看：$o"; fail=1; }
o=$(run 900 0); [ "$o" = "1 0 0 1 0 0" ] || { echo "FAIL ST_CHECK_EVERY=0 应当按 3 轮算，不能除以零：$o"; fail=1; }
[ $fail = 0 ] && echo "st_throttle_test: PASS" || exit 1
