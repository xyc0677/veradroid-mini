#!/bin/sh
# #776 #785：回 Kindle 时框架起得慢（超过 105 秒），Kindle 会当它卡死：抓现场 + 整个重启。fw_slow_guard 到 75 秒暂停它的计时进程，
# 框架起好（或 290 秒）放开。平常几十秒就起好的，一下都不碰；别的 lipc-wait-event 不碰。
R=$(cd "$(dirname "$0")/.." && pwd); fail=0
[ -d "$R/host/legacy" ] && L="host/legacy host/k49 host/pw6" || L=host
for l in $L; do
    T=$(mktemp -d); mkdir -p $T/p/50 $T/p/51
    sed -n '/^fw_slow_guard() {/,/^}/p' "$R/$l/boot/lib/framework.sh" > $T/g.sh; [ -s $T/g.sh ] || { echo "FAIL $l: no guard"; fail=1; continue; }
    printf 'lipc-wait-event\0-s\000180\0com.lab126.appmgrd\0appStarted\0' > $T/p/50/cmdline; printf 'lipc-wait-event\0-s\000105\0com.lab126.kaf\0FrameworkStarted\0' > $T/p/51/cmdline
    # UP = 第几秒框架起好；计时进程没被暂停时，起好那一刻自己退出
    cat > $T/run.sh <<'X'
echo 1000.5 9 > $T/p/uptime; : > $T/kills
now() { echo $(($(cut -d. -f1 $T/p/uptime) - 1000)); }
pidof() { if [ "$(now)" -ge $UP ] && ! grep -q STOP $T/kills; then echo 50; else echo "50 51"; fi; }
kill() { echo "$(now) $*" >> $T/kills; }
sleep() { echo "$((1000 + $(now) + $1)).5 9" > $T/p/uptime; }
lipc-get-prop() { [ "$(now)" -ge $UP ] && echo 1 || echo 0; }
X
    run() { { cat $T/run.sh; cat $T/g.sh; echo 'fw_slow_guard; wait'; } > $T/r.sh; UP=$1 T=$T VD_PROCFS=$T/p LOG=$T/log FW_SLOW_S=$2 bash $T/r.sh; tr '\n' ',' < $T/kills; }
    g=$(run 50 75); [ -z "$g" ] || { echo "FAIL $l normal start touched: $g"; fail=1; }
    g=$(run 140 75); [ "$g" = "76 -STOP 51,140 -CONT 51," ] || { echo "FAIL $l slow start: $g"; fail=1; }
    g=$(run 9999 75); [ "$g" = "76 -STOP 51,290 -CONT 51," ] || { echo "FAIL $l never starts: $g"; fail=1; }
    g=$(run 140 0); [ -z "$g" ] || { echo "FAIL $l FW_SLOW_S=0: $g"; fail=1; }
    [ "$(grep -c '^ *fw_slow_guard ' "$R/$l/boot/lib/framework.sh")" = 1 ] || { echo "FAIL $l: guard not called"; fail=1; }
    rm -rf $T
done
[ $fail = 0 ] && echo "PASS fw-slow-guard"; exit $fail
