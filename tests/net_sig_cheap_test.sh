#!/bin/sh
# 网络巡检少起进程（network.sh net_watch_tick）：先看不起进程的粗略签名（默认路由、网卡序号、DNS），和上一轮一样就沿用上一轮的
# 完整签名，不跑 ip / awk；变了、或者每 5 轮，才跑一次完整的 net_sig。走查 12-25 Mini 按函数的表：net_watch_tick 占 13%。
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
bad() { echo "FAIL $*"; fail=1; }
route() { printf 'Iface\tDestination\tGateway\tFlags\nwlan0\t0003A8C0\t00000000\t0001\nwlan0\t00000000\t%s\t0003\n' "$1" > $T/route; }
route 0103A8C0
out=$(W=$T/w2 X=$T/w2/kfb NET_ROUTE_PROC=$T/route NET_SYS=$T/sys NET_RESOLV=$T/resolv NET_UPTIME=$T/up NET_CHECK_S=0 sh -c '
    mkdir -p "$X" "$NET_SYS/wlan0"; echo 3 > "$NET_SYS/wlan0/ifindex"; echo "nameserver <kindle-ip>" > "$NET_RESOLV"; echo "100.0 1" > "$NET_UPTIME"; touch "$W/booted"
    . host/boot/lib/network.sh 2>/dev/null
    t() { :; }; status_write() { :; }; net_frozen() { return 1; }
    net_heal_kick() { echo "kick:$1" >> "$W/kicks"; }
    IP=<kindle-ip>
    net_sig() { echo x >> "$W/full.calls"; echo "wlan0 3 $IP/24 <kindle-ip> <kindle-ip>,"; }
    n() { if [ -f "$1" ]; then wc -l < "$1" | tr -d " "; else echo 0; fi; }
    net_sig_cheap; echo "cheap=[$NSC]"
    net_watch_tick; echo "1:full=$(n $W/full.calls) kicks=$(n $W/kicks)"
    net_watch_tick; net_watch_tick; net_watch_tick; echo "2:full=$(n $W/full.calls)"
    IP=<kindle-ip>; net_watch_tick; echo "3:full=$(n $W/full.calls) kicks=$(n $W/kicks) $(cat $W/kicks 2>/dev/null | tr "\n" " ")"
    printf "Iface\tDestination\tGateway\tFlags\nwlan0\t00000000\t0203A8C0\t0003\n" > "$NET_ROUTE_PROC"
    net_watch_tick; echo "4:full=$(n $W/full.calls)"
    : > "$NET_ROUTE_PROC"; net_sig() { echo x >> "$W/full.calls"; echo none; }
    net_watch_tick; echo "5:full=$(n $W/full.calls) sig=$(cat $W/net.sig)"
    NET_SIG_FULL=1; net_watch_tick; net_watch_tick; echo "6:full=$(n $W/full.calls)"
    NET_ROUTE_PROC=$W/nofile; NET_SIG_FULL=5; net_watch_tick; net_watch_tick; echo "7:full=$(n $W/full.calls)"
' 2>/dev/null)
want='cheap=[wlan0 3 0103A8C0 <kindle-ip>,]
1:full=1 kicks=0
2:full=1
3:full=2 kicks=1 kick:change 
4:full=3
5:full=4 sig=none
6:full=6
7:full=8'
[ "$out" = "$want" ] || bad "结果不对：$(echo "$out" | tr '\n' ';')"
# 开关写成 0、空、不是数字：都按 5 轮算，不能除以零（第一版就是没设开关时除以零，会把看门狗循环弄死）
for v in "" 0 abc; do
    o=$(W=$T/w3 X=$T/w3/kfb NET_ROUTE_PROC=$T/route NET_SYS=$T/sys NET_RESOLV=$T/resolv NET_UPTIME=$T/up NET_CHECK_S=0 NET_SIG_FULL="$v" sh -c '
        rm -rf "$W"; mkdir -p "$X"; touch "$W/booted"; . host/boot/lib/network.sh 2>/dev/null
        t() { :; }; status_write() { :; }; net_frozen() { return 1; }; net_heal_kick() { :; }
        net_sig() { echo "wlan0 3 1/24 g d,"; }
        net_watch_tick; net_watch_tick; net_watch_tick; echo alive' 2>&1 | tail -1)
    [ "$o" = alive ] || bad "NET_SIG_FULL=[$v] 时 net_watch_tick 出错：$o"
done
[ $fail = 0 ] && echo "net_sig_cheap_test: PASS" || exit 1
