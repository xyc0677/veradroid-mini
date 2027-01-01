#!/bin/sh
# 醒来那几秒里又进了屏保（连按两次电源键，#815）：真的 sleep.sh + 假 lipc（事件是广播：只有当时正在等的订阅者收得到，和真的一样）。
#  A 处理醒来的过程中来了 goingToScreenSaver：最后必须回到屏保（以前漏掉，屏上停着书页休眠，像死机）
#  B 没有第二次：一直是 active，守候过一会儿就撤掉；之后正常进屏保照样收到
#  C 按了三下（又醒了）：不再拉回屏保
#  D SLEEP_REGAP=0：不起守候
#  E 事件抢在守候起来之前（谁都没收到）：过后核对 powerd 的状态，也要回到屏保
# 假的 lipc-wait-event 照真的来：只订一个事件时只打印数值，订多个才打印“事件名 数值”（以前假的总打印事件名，真机上没生效却测过了）
# 用法：sh tests/sleep_regap_test.sh [sleep.sh …]
cd "$(dirname "$0")/.." || exit 2
[ $# -gt 0 ] || { for f in host/boot/lib/sleep.sh host/pw6/boot/lib/sleep.sh host/k49/boot/lib/sleep.sh host/legacy/boot/lib/sleep.sh; do [ -f $f ] && set -- "$@" $f; done; }
command -v perl >/dev/null 2>&1 || { echo "sleep_regap_test: skipped (no perl)"; exit 0; }
T0=$(mktemp -d "${TMPDIR:-/tmp}/vd-regap.XXXXXX") || exit 2
trap 'touch "$T0"/*/stop 2>/dev/null; sleep 0.4; rm -rf "$T0"' EXIT
one() {   # <sleep.sh> <用例> <目录>
    S=$1; C=$2; T=$3; mkdir -p "$T/bin"
    printf '#!/bin/sh\ncase "$*" in *isScreenSaver*) exit 1 ;; esac\ncat "%s/state"\n' "$T" > "$T/bin/lipc-get-prop"
    cat > "$T/bin/lipc-wait-event" <<EOF
#!/bin/sh
n=\$(wc -l < "$T/events"); echo "\$2" >> "$T/subs"
while [ ! -f "$T/stop" ]; do
    m=\$(wc -l < "$T/events")
    while [ \$n -lt \$m ]; do n=\$((n + 1)); ev=\$(sed -n \${n}p "$T/events"); case ",\$2," in *",\$ev,"*) case "\$2" in *,*) echo "\$ev 2" ;; *) echo 2 ;; esac; exit 0 ;; esac; done
    sleep 0.05
done
EOF
    printf '#!/bin/sh\nexec perl -e '"'"'select(undef,undef,undef,$ARGV[0]/1000000)'"'"' "${1:-0}"\n' > "$T/bin/usleep"
    chmod +x "$T/bin/"*; PATH="$T/bin:$PATH"; export PATH
    W=$T/w; X=$T/x; VD=$T/vd; SYS=$T/sys; LOG=$T/log; mkdir -p "$W" "$X/ctl" "$VD" "$SYS"; : > "$T/events"; : > "$T/applied"; echo screenSaver > "$T/state"
    vd_timeout() { shift; "$@"; }; freezer_state() { echo THAWED; }; kindle_ui_mode() { echo stop; }; alive() { return 0; }
    rd() { eval "$1="; [ -r "$2" ] && read -r "$1" < "$2"; return 0; }
    t() { echo "$*" >> "$LOG"; }
    . "$S"
    t() { echo "$*" >> "$LOG"; }; sleep_plog() { echo "$*" >> "$LOG"; }
    sleep_apply() { echo "$1" >> "$T/applied"; echo "$1" > "$W/sleep.cur"; case "$1" in saver) : > "$W/saver_frozen" ;; active) sleep 1.5; rm -f "$W/saver_frozen" ;; esac; }
    SLEEP_REGAP_S=1; [ $C = D ] && SLEEP_REGAP=0
    ( sleep_watch ) </dev/null >/dev/null 2>&1 &
    echo $! > "$W/sleep.pid"
    ev() { echo "$2" > "$T/state"; echo "$1" >> "$T/events"; }
    sleep 1.5; ev outOfScreenSaver active; sleep 0.8
    case $C in
    A) ev goingToScreenSaver screenSaver ;;
    E) echo screenSaver > "$T/state" ;;
    C) ev goingToScreenSaver screenSaver; sleep 0.2; ev outOfScreenSaver active ;;
    D) grep -qx goingToScreenSaver "$T/subs" && echo "FAIL $S: (D) SLEEP_REGAP=0 still started the watcher" ;;
    esac
    sleep 3.2; last=$(tail -1 "$T/applied")
    case $C in
    A|E) [ "$last" = saver ] || echo "FAIL $S: ($C) the second press during the wake was missed, last applied: $last" ;;
    B)  [ "$last" = active ] || echo "FAIL $S: (B) went to $last without an event"
        [ -f "$W/sleep.again.pid" ] && echo "FAIL $S: (B) the extra watcher is still there"
        ev goingToScreenSaver screenSaver; sleep 0.6
        [ "$(tail -1 "$T/applied")" = saver ] || echo "FAIL $S: (B) a normal screen saver afterwards was missed" ;;
    C) [ "$last" = active ] || echo "FAIL $S: (C) pressed three times, ended in $last" ;;
    esac
    rm -f "$W/sleep.pid"; touch "$T/stop"
}
k=0; for s in "$@"; do for c in A B C D E; do k=$((k + 1)); ( one "$s" $c "$T0/$k" ) > "$T0/$k.res" 2>/dev/null </dev/null & done; done; wait
cat "$T0"/*.res | grep FAIL && exit 1
echo "sleep_regap_test: PASS ($k)"
