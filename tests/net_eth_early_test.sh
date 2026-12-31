#!/bin/sh
# 醒来后早查以太网跟踪（hostnet_eth_early）：正常时不动、正在连时不动、连看两次都没网络才重来；重来到一半被杀也能改回 DHCP。不需要设备。
cd "$(dirname "$0")/.." || exit 2
T=$(mktemp -d) || exit 2; trap 'rm -rf "$T"' EXIT; rc=0; n=0
for N in $(ls host/boot/lib/network.sh host/pw6/boot/lib/network.sh host/k49/boot/lib/network.sh host/legacy/boot/lib/network.sh 2>/dev/null); do
    n=$((n+1)); D=$T/$n; mkdir -p "$D/w/kfb" "$D/s/data"
    out=$(D=$D N=$N sh -c '
        W=$D/w; X=$W/kfb; SYS=$D/s; LOG=$D/log; : > $LOG; NET_UPTIME=$D/up; echo "5000.0 1" > $NET_UPTIME
        t() { echo "$*" >> $LOG; }; vd_slog() { :; }
        . "$N"
        sleep() { echo "sleep $1" >> $D/calls; }
        SIG="wlan0 5 10.0.0.5/24 10.0.0.1 10.0.0.1,"; net_sig() { echo "$SIG"; }; net_host_up() { return 0; }; net_frozen() { [ -f $D/frozen ]; }
        hostnet_write() { :; }; hostnet_fix_rules() { :; }; netd_wedged() { return 1; }; net_slirp_dns() { :; }; net_dns_flush() { :; }; portal_check() { :; }; net_offline_sync() { :; }
        printf "iface=wlan0\n" > $X/hostnet; : > $W/booted; echo chroot > $W/mode
        # $D/seq 每行是一次 dumpsys 的结果：ok / null；用完了重复最后一行。改回 DHCP 以后变成 ok
        adb_sh_t() { case "$2" in
            *UNASSIGNED*) echo UN >> $D/calls; echo UNASSIGNED > $D/ip; [ -f $D/die ] && exit 0 ;;
            *"s16 DHCP"*) echo DHCP >> $D/calls; echo DHCP > $D/ip; echo ok > $D/seq ;;
            *) echo dump >> $D/calls; l=$(head -1 $D/seq); [ $(wc -l < $D/seq) -gt 1 ] && { sed 1d $D/seq > $D/seq2; mv $D/seq2 $D/seq; }
               echo "    Link state: up"; [ $l = null ] && echo "  NetworkAgent: null" || echo "  NetworkAgent: Handler (x) {1}"; echo "  IP assignment: $(cat $D/ip)"; echo "  Proxy settings: NONE" ;; esac; }
        net_probe() { [ "$(head -1 $D/seq)" = ok ] || return 1; NP_OK=x; return 0; }
        run() { : > $D/calls; : > $LOG; echo "${3:-DHCP}" > $D/ip; printf "$2" > $D/seq; ( net_heal "${4:-resume}" ); echo "$1 kick=$(grep -c DHCP $D/calls) dumps=$(grep -c dump $D/calls) early=$(grep -c "early" $LOG) slow=$(grep -c "cannot reach" $LOG) ip=$(cat $D/ip) mark=$(ls $SYS/data/.vd-ethkick 2>/dev/null | wc -l | tr -d " ")"; }
        run HEALTHY "ok\n"
        run CONNECTING "null\nok\n"
        run STUCK "null\n"
        run PERIODIC "ok\n" DHCP periodic
        : > $D/die; run KILLED "null\n"; rm -f $D/die
        run RESUMED "null\n" UNASSIGNED
        run USERSET "null\n" UNASSIGNED
        echo slirp > $W/mode; net_slirp_alive() { return 0; }; net_slirp_restart() { :; }; run SLIRP "ok\n"
    ' 2>&1)
    want() { echo "$out" | grep -qE "^$1 $2\$" && echo "ok   $N: $3" || { echo "FAIL $N: $3 -> $(echo "$out" | grep "^$1")"; rc=1; }; }
    want HEALTHY 'kick=0 dumps=1 early=0 slow=0 ip=DHCP mark=0' '网络正常：只看一次，不动它'
    want CONNECTING 'kick=0 dumps=[23] early=[01] slow=0 ip=DHCP mark=0' '正在连：第二眼已经好了，不打断'
    want STUCK 'kick=1 dumps=[0-9]+ early=1 slow=0 ip=DHCP mark=0' '真卡住：不等探测超时就重来'
    want PERIODIC 'kick=0 dumps=0 early=0 slow=0 ip=DHCP mark=0' '定时检查不多花这一次查询'
    want KILLED 'kick=0 dumps=[0-9]+ early=0 slow=0 ip=UNASSIGNED mark=1' '（模拟重来到一半被杀）'
    want RESUMED 'kick=1 dumps=[0-9]+ early=1 slow=0 ip=DHCP mark=0' '下次能接着改回 DHCP'
    want USERSET 'kick=0 dumps=[0-9]+ early=0 slow=1 ip=UNASSIGNED mark=0' '没有记号的 UNASSIGNED 不是我们改的，不动'
    want SLIRP 'kick=0 dumps=0 early=0 slow=0 ip=DHCP mark=0' '不共用网络的机型不受影响'
done
[ $rc = 0 ] && echo "PASS net-eth-early"; exit $rc
