#!/bin/sh
# 屏保轮询（host/boot/lib/sleep.sh sleep_poll_saver_body，perf/battery）：出屏保事件守候活着时，头 3 次每秒、之后每 20 秒问一次 powerd；
# 另：EventHub 输入设备不挂唤醒源（host/boot/lib/container.sh epwfix_*）：libinputflinger.so 副本只在已知偏移 20 字节对上时把 movt 换成 nop.w。
cd "$(dirname "$0")/.." || exit 2
fail=0
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
naps() {   # naps <sleep.sh> <守候活着 0|1> [环境]：跑 20 轮，输出每轮的等待秒数（空格分隔）
    S=$1; EVW=$2; shift 2
    (
        W=$T/w; X=$T/x; VD=$T/vd; SYS=$T/sys; LOG=$T/log
        rm -rf "$W" "$X" "$T/naps"; mkdir -p "$W" "$X/ctl" "$VD" "$SYS"
        export W X VD SYS LOG
        for kv in "$@"; do export "$kv"; done
        t() { :; }; sleep_plog() { :; }; alive() { return 0; }; freezer_state() { echo FROZEN; }; kindle_ui_mode() { echo stop; }
        SLEEP_SAVER_EV=0
        . "$S"
        sleep_apply() { echo "$1" > "$W/sleep.cur"; }
        sleep_raw_state() { echo screenSaver; }
        sleep_saver_evw_start() { :; }
        if [ "$EVW" = 1 ]; then sleep_evw_alive() { return 0; }; else sleep_evw_alive() { return 1; }; fi
        sleep() { echo "$1" >> "$T/naps"; [ "$(wc -l < "$T/naps")" -ge 20 ] && rm -f "$W/sleep.pid"; return 0; }
        me=$$; echo $$ > "$W/sleep.pid"; echo saver > "$W/sleep.cur"; : > "$W/saver_frozen"
        sleep_poll_saver >/dev/null 2>&1
    )
    tr '\n' ' ' < "$T/naps" 2>/dev/null
}
want_evw="1 1 1 20 20 20 20 20 20 20 20 20 20 20 20 20 20 20 20 20 "
want_old="1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 5 5 5 5 5 "
S=host/boot/lib/sleep.sh
got=$(naps $S 1); [ "$got" = "$want_evw" ] || { echo "FAIL $S: watcher alive, naps: $got"; fail=1; }
got=$(naps $S 0); [ "$got" = "$want_old" ] || { echo "FAIL $S: no watcher, naps: $got"; fail=1; }
got=$(naps $S 1 SLEEP_POLL_SAVER_EVW_S=5 SLEEP_POLL_FAST_EVW_N=15); [ "$got" = "$want_old" ] || { echo "FAIL $S: switch back to old pace, naps: $got"; fail=1; }

# ---- epwfix ----
C=host/boot/lib/container.sh
grep -q '^    epwfix_prepare ' $C || { echo "FAIL $C: container_start does not call epwfix_prepare"; fail=1; }
grep -q '^        epwfix_mount ' $C || { echo "FAIL $C: run_in_ns does not call epwfix_mount"; fail=1; }
run() { R=$T/r W=$T/w sh -c 't() { echo "LOG $*"; }; eval "$(sed -n "/^ALARMFIX_LIB=/,/^alarmfix_mount()/p;/^EPWFIX_LIB=/,/^epwfix_mount()/p" '"$C"' | grep -v "^alarmfix_mount()\|^epwfix_mount()")"; '"$1"; }
hexput() { printf "$(awk -v s="$2" 'BEGIN{h="0123456789abcdef";s=tolower(s);for(i=1;i<=length(s);i+=2){v=(index(h,substr(s,i,1))-1)*16+index(h,substr(s,i+1,1))-1;printf "\\%03o",v}}')" | dd of="$1" bs=1 seek="$3" conv=notrunc 2>/dev/null; }
mk() { mkdir -p "${1%/*}"; dd if=/dev/zero of="$1" bs=267876 count=1 2>/dev/null; hexput "$1" "$2" "$3"; }
OLD=01214246c2f2000143f9cf0a96f86101002808bf
NEW=01214246aff3008043f9cf0a96f86101002808bf
L=$T/r/system/lib/libinputflinger.so
mkdir -p $T/w
for off in 125594 125738; do      # a7 / k49 镜像、a9 镜像
    rm -rf $T/w/epwfix; mk $L $OLD $off; before=$(cksum < $L)
    case "$(run epwfix_prepare)" in *"LOG epwfix: input devices without EPOLLWAKEUP"*) ;; *) echo "FAIL epwfix $off: not patched"; fail=1 ;; esac
    [ "$(cksum < $L)" = "$before" ] || { echo "FAIL epwfix $off: image library changed"; fail=1; }
    [ "$(run "alarmfix_hex \$W/epwfix/lib.so $off 20")" = $NEW ] || { echo "FAIL epwfix $off: movt not replaced"; fail=1; }
    [ "$(cmp -l $L $T/w/epwfix/lib.so | wc -l | tr -d ' ')" = 3 ] || { echo "FAIL epwfix $off: other bytes changed"; fail=1; }
done
rm -rf $T/w/epwfix; mk $L $OLD 125594
EPW_FIX=0 run epwfix_prepare >/dev/null; [ -e $T/w/epwfix ] && { echo "FAIL epwfix: EPW_FIX=0 still patched"; fail=1; }
mk $L $OLD 125600; run epwfix_prepare >/dev/null; [ -e $T/w/epwfix ] && { echo "FAIL epwfix: patched at an unknown offset"; fail=1; }
mk $L $NEW 125594; run epwfix_prepare >/dev/null; [ -e $T/w/epwfix ] && { echo "FAIL epwfix: patched an already fixed library"; fail=1; }
[ $fail = 0 ] && echo "battery_wake: ok"
exit $fail
