#!/bin/sh
# S10（#367）：唤醒后断网。以前 net_heal resume 一律等到第 6 秒才推 Wi-Fi；现在醒来一发现断开、Kindle 又没在自己重连就立刻推，
# wpa_supplicant / wifid 正在扫描、认证、关联、握手、等地址时不推（不打断它），在连超过 10 秒才推；看不出状态时照旧第 6 秒推。
# Mini 的 network.sh（同完整版三条线）用桩跑一遍 net_heal resume 的等待循环，数推了几次、在第几轮推。
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p $T/bin; echo "5000.00 1" > $T/uptime; NET_UPTIME=$T/uptime; export NET_UPTIME
# wpa_cli 桩：按 $T/round 输出 $T/wpa.<轮> 或 $T/wpa（没有文件 = 失败）
cat > $T/bin/wpa_cli <<'S'
#!/bin/sh
[ -f "$TT/hang" ] && exec sleep 10
r=$(cat "$TT/round" 2>/dev/null); f=$TT/wpa.$r; [ -f "$f" ] || f=$TT/wpa
[ -f "$f" ] || exit 1
echo "bssid=00:11:22:33:44:55"; echo "wpa_state=$(cat "$f")"
S
chmod +x $T/bin/wpa_cli
# lipc 桩（函数名带连字符在 POSIX sh 里不合法，做成可执行文件）：cmState 读 $T/cm；ensureConnection 记下当时的轮次
printf '#!/bin/sh\n[ -f "$TT/hang" ] && exec sleep 10\ncat "$TT/cm" 2>/dev/null\n' > $T/bin/lipc-get-prop
printf '#!/bin/sh\ncase "$*" in *ensureConnection*) cat "$TT/round" >> "$TT/nudge" ;; esac\nexit 0\n' > $T/bin/lipc-set-prop
chmod +x $T/bin/lipc-get-prop $T/bin/lipc-set-prop
for h in mini; do
    f=host/boot/lib/network.sh
    sh -n $f || fail "syntax $f"
    grep -q '^wifi_reconn()' $f || fail "$h: wifi_reconn missing"
    grep -q 'wifi_wake_due \$i' $f || fail "$h: net_heal does not ask wifi_wake_due each round"
    grep -q '\[ \$i -eq 3 \]' $f && fail "$h: net_heal still nudges at a fixed 6 s"
    grep -q 'tm_log wifi ' $f || fail "$h: no timing.log wifi event after wake"
done

# 跑一回：$1 = 线，$2 = 几轮后 Kindle 有网（99 = 一直没有），$3 = wifi_state；wpa / cm 状态由调用前写的文件给。输出 nudges / 轮次
run() (
    TT=$T; export TT
    W=$T/w; X=$W/kfb; rm -rf $W; mkdir -p $X; LOG=$T/log; : > $LOG; : > $T/nudge; echo 0 > $T/round
    touch $W/booted
    PATH=$T/bin:$PATH
    [ -f $T/nowpa ] && mv $T/bin/wpa_cli $T/wpa_cli.off
    . host/boot/lib/network.sh
    t() { echo "$*" >> $LOG; }
    vd_timeout() { shift; "$@"; }
    tm_now() { TM_NOW=1000; }; tm_log() { echo "$*" >> $T/tm; }
    wifi_state() { [ -f $T/hangws ] && command sleep 10; echo "$WS"; }
    usleep() { command sleep 0.1; }
    wifi_dev() { echo wlan0; }
    wifi_set() { echo "on $(cat $T/round)" >> $T/nudge; }
    net_frozen() { return 1; }
    net_host_up() { [ "$(cat $T/round)" -ge "$UPAT" ]; }
    net_sig() { echo "wlan0 3 10.0.0.2/24 10.0.0.1 10.0.0.1,"; }
    net_offline_sync() { :; }; net_slirp_dns() { :; }; portal_check() { :; }; net_probe() { NP_OK=x; return 0; }
    sleep() { echo $(( $(cat $T/round) + 1 )) > $T/round; }
    NET_SETTLE_S=0; UPAT=$2; WS=$3
    net_heal resume
    [ -f $T/wpa_cli.off ] && mv $T/wpa_cli.off $T/bin/wpa_cli
    tr '\n' ' ' < $T/nudge
)
for h in mini; do
    rm -f $T/wpa* $T/cm $T/nowpa $T/tm
    # 1. 断开、没在连：第 0 轮就推（以前第 3 轮 = 6 秒）
    echo DISCONNECTED > $T/wpa
    r=$(run $h 4 1); [ "$r" = "0 " ] || fail "$h: disconnected after wake: nudges at rounds '$r', want '0 '"
    grep -q 'resume: kindle back online, nudged=1' $T/tm || fail "$h: timing.log wifi event missing"
    # 2. 正在扫描 / 关联，4 轮（8 秒）后自己连上：一次都不推
    echo SCANNING > $T/wpa; echo ASSOCIATING > $T/wpa.2; echo COMPLETED > $T/wpa.3
    r=$(run $h 4 1); [ -z "$r" ] || fail "$h: kindle reconnecting by itself was interrupted (nudges '$r')"
    grep -q 'reconnecting by itself' $T/log || fail "$h: no log line for leaving the reconnect alone"
    rm -f $T/wpa.*
    # 3. 一直在连、一直连不上：超过 10 秒（第 5 轮之后）推一次
    echo AUTHENTICATING > $T/wpa
    r=$(run $h 99 1); [ "$r" = "5 " ] || fail "$h: stuck reconnect: nudges at '$r', want '5 '"
    # 4. 在连一阵后停住变成断开：马上推
    echo SCANNING > $T/wpa; echo DISCONNECTED > $T/wpa.2; echo DISCONNECTED > $T/wpa.3
    r=$(run $h 4 1); [ "$r" = "2 " ] || fail "$h: reconnect gave up: nudges at '$r', want '2 '"
    rm -f $T/wpa.*
    # 5. 一直断开：推两次（第 0 轮、第 5 轮），不再多
    echo INACTIVE > $T/wpa
    r=$(run $h 99 1); [ "$r" = "0 5 " ] || fail "$h: still disconnected: nudges at '$r', want '0 5 '"
    # 6. 没有 wpa_cli，wifid cmState 在连：不推；cmState NA：马上推；什么都读不到：照旧第 3 轮（6 秒）
    rm -f $T/wpa; touch $T/nowpa
    echo CONNECTING > $T/cm; r=$(run $h 3 1); [ -z "$r" ] || fail "$h: cmState CONNECTING interrupted (nudges '$r')"
    echo NA > $T/cm; r=$(run $h 3 1); [ "$r" = "0 " ] || fail "$h: cmState NA: nudges at '$r', want '0 '"
    rm -f $T/cm; r=$(run $h 6 1); [ "$r" = "3 " ] || fail "$h: unknown state: nudges at '$r', want the old '3 '"
    rm -f $T/nowpa
    # 8. 查询卡住（wpa_cli、lipc 都不回答）：共用 3 秒截止，按“没在重连”第 0 轮就推，整段判断不超过 3 秒（以前各 3 秒、最坏 9 秒）
    echo DISCONNECTED > $T/wpa; touch $T/hang; s0=$(date +%s)
    r=$(run $h 1 1); s1=$(date +%s); rm -f $T/hang
    [ "$r" = "0 " ] || fail "$h: queries hanging: nudges at '$r', want '0 ' (timeout = not reconnecting)"
    [ $((s1 - s0)) -le 4 ] || fail "$h: queries hanging took $((s1 - s0)) s, want <= 3 s + slack"
    grep -q 'timeout: wpa cm' $T/log || fail "$h: log does not say which queries timed out"
    # 9. 连 Kindle 的 Wi-Fi 开关也问不出来：照样推（按开着处理），不再去问一遍
    touch $T/hang $T/hangws; s0=$(date +%s)
    r=$(run $h 1 1); s1=$(date +%s); rm -f $T/hang $T/hangws
    [ "$r" = "0 " ] || fail "$h: wifi state query hanging: nudges at '$r', want '0 '"
    [ $((s1 - s0)) -le 4 ] || fail "$h: wifi state query hanging took $((s1 - s0)) s"
    # 7. Kindle 认为 Wi-Fi 关着、进屏保前是开着的：还是第 3 轮补开（醒来那一下 Kindle 自己可能正要开）
    r=$(W=$T/w; run_wason() { :; }; echo DISCONNECTED > $T/wpa; TT=$T; (
        W=$T/w; X=$W/kfb; rm -rf $W; mkdir -p $X; touch $W/booted $W/wifi.wason; : > $T/nudge; echo 0 > $T/round; LOG=$T/log
        PATH=$T/bin:$PATH; export TT
        . host/boot/lib/network.sh
        t() { :; }; vd_timeout() { shift; "$@"; }; usleep() { command sleep 0.1; }; tm_now() { TM_NOW=1; }; tm_log() { :; }
        wifi_state() { [ -f $T/on ] && echo 1 || echo 0; }; wifi_dev() { echo wlan0; }
        rm -f $T/cm
        wifi_set() { echo "on $(cat $T/round)" >> $T/nudge; touch $T/on; }
        net_frozen() { return 1; }; net_host_up() { [ "$(cat $T/round)" -ge 5 ]; }
        net_sig() { echo "wlan0 3 10.0.0.2/24 10.0.0.1 10.0.0.1,"; }
        net_offline_sync() { :; }; net_slirp_dns() { :; }; portal_check() { :; }; net_probe() { return 0; }
        sleep() { echo $(( $(cat $T/round) + 1 )) > $T/round; }; NET_SETTLE_S=0
        rm -f $T/on; net_heal resume; tr '\n' ' ' < $T/nudge ))
    [ "$r" = "on 3 3 " ] || fail "$h: wifi left off after wake: '$r', want 'on 3 3 ' (turned on + ensureConnection at round 3)"
    # 10. 冷却期（第 1-4 轮）不跑 wifi_wake_query：即使 lipc 卡住，第 0 轮推完后到第 5 轮才再查，总耗时仅 2 次超时以内
    rm -f $T/wpa* $T/cm $T/nowpa
    echo DISCONNECTED > $T/wpa
    r=$(TT=$T; (
        W=$T/w; X=$W/kfb; rm -rf $W; mkdir -p $X; touch $W/booted; : > $T/nudge; : > $T/qcnt; echo 0 > $T/round; LOG=$T/log
        PATH=$T/bin:$PATH; export TT
        . host/boot/lib/network.sh
        t() { echo "$*" >> $LOG; }; vd_timeout() { shift; "$@"; }; usleep() { command sleep 0.1; }; tm_now() { TM_NOW=1; }; tm_log() { :; }
        wifi_wake_query() { echo 1 >> $T/qcnt; WQ_WS=1; WQ_WPA=DISCONNECTED; WQ_CM=NA; WQ_TO=; }
        wifi_dev() { echo wlan0; }; net_frozen() { return 1; }; net_host_up() { [ "$(cat $T/round)" -ge 6 ]; }
        net_sig() { echo "wlan0 3 10.0.0.2/24 10.0.0.1 10.0.0.1,"; }
        net_offline_sync() { :; }; net_slirp_dns() { :; }; portal_check() { :; }; net_probe() { NP_OK=x; return 0; }
        sleep() { echo $(( $(cat $T/round) + 1 )) > $T/round; }; NET_SETTLE_S=0
        net_heal resume
        echo "$(wc -l < $T/qcnt | tr -d ' ')" ))
    [ "$r" = "2" ] || fail "$h: cooldown rounds should skip wifi_wake_query (got $r queries, want 2)"
    # 11. wifi.useroff 存在且无网：resume 直接跳过，不推不空等
    r=$(TT=$T; (
        W=$T/w; X=$W/kfb; rm -rf $W; mkdir -p $X; touch $W/booted $W/wifi.useroff; : > $T/nudge; echo 0 > $T/round; LOG=$T/log
        PATH=$T/bin:$PATH; export TT
        . host/boot/lib/network.sh
        t() { echo "$*" >> $LOG; }; vd_timeout() { shift; "$@"; }; usleep() { command sleep 0.1; }; tm_now() { TM_NOW=1; }; tm_log() { :; }
        wifi_state() { echo 0; }; wifi_dev() { echo wlan0; }; net_frozen() { return 1; }; net_host_up() { return 1; }
        sleep() { echo $(( $(cat $T/round) + 1 )) > $T/round; }; NET_SETTLE_S=0
        net_heal resume
        echo "$(cat $T/round):$(tr '\n' ' ' < $T/nudge)" ))
    [ "$r" = "0:" ] || fail "$h: wifi.useroff should skip resume wait immediately (got '$r', want '0:')"
    # 12. sleep_wifi_restore 在 sleep.sh 中早于 android_thaw 调用
    awk '/^    active\)$/ { in_act = 1 } in_act && /sleep_wifi_restore/ && !a { a = NR } in_act && /android_thaw/ && !b { b = NR } END { exit !(a && b && a < b) }' host/boot/lib/sleep.sh \
        || fail "$h: sleep_wifi_restore should run before android_thaw on wake"
done
echo "PASS wifi_wake_nudge (mini)"
