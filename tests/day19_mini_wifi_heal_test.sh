#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Day 19A (#367): Mini 同步锁屏唤醒后 Wi-Fi 假连接过滤与唤醒一次性自愈
set -u
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
pass() { echo "PASS: $*"; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

# 1. 脚本语法校验（POSIX sh）
for f in host/boot/lib/status.sh host/boot/lib/network.sh host/boot/lib/cmd.sh host/boot/lib/sleep.sh; do
    sh -n "$f" || fail "syntax: $f"
done
pass "host/boot/lib/{status,network,cmd,sleep}.sh sh -n"

# 2. status.sh 假连接拦截与 wificonn 上报单测
mkdir -p "$T/st/w" "$T/st/x/ctl" "$T/st/vd" "$T/st/sys" "$T/st/bin" "$T/st/net/wlan0"
cat > "$T/st/bin/lipc-get-prop" <<'EOF'
#!/bin/sh
case "$*" in
    *battLevel*) echo 80 ;;
    *isCharging*) echo 0 ;;
    *flIntensity*) echo 8 ;;
    *flMaxIntensity*) echo 24 ;;
    *screenSaverTimeout*) echo 600 ;;
    *alsLux*) echo -1 ;;
    *) echo "" ;;
esac
EOF
cat > "$T/st/bin/ifconfig" <<'EOF'
#!/bin/sh
[ "$1" = "wlan0" ] && cat "$ST_IFCFG" 2>/dev/null || exit 1
EOF
cat > "$T/st/bin/iwgetid" <<'EOF'
#!/bin/sh
cat "$ST_SSID" 2>/dev/null
EOF
cat > "$T/st/bin/lipc-hash-prop" <<'EOF'
#!/bin/sh
cat "$ST_HASH" 2>/dev/null
EOF
chmod +x "$T/st/bin/lipc-get-prop" "$T/st/bin/ifconfig" "$T/st/bin/iwgetid" "$T/st/bin/lipc-hash-prop"

run_status() {
    (
        set +u
        PATH="$T/st/bin:$PATH"
        W="$T/st/w"; X="$T/st/x"; VD="$T/st/vd"; SYS="$T/st/sys"
        NET_SYS="$T/st/net"; NET_ROUTE="$T/st/route"
        ST_IFCFG="$T/st/ifcfg"; ST_SSID="$T/st/ssid"; ST_HASH="$T/st/hash"
        FL_WARM=none
        export PATH W X VD SYS NET_SYS NET_ROUTE ST_IFCFG ST_SSID ST_HASH FL_WARM
        wifi_state() { cat "$T/st/ws"; }
        lowmem() { return 1; }
        kindle_ui_mode() { echo keep; }
        vd_timeout() { shift; "$@"; }
        . "host/boot/lib/status.sh"
        status_write
    )
}

# Case A: 正常在线（operstate=up + 默认路由 + 合法 IP）
echo 1 > "$T/st/ws"
echo up > "$T/st/net/wlan0/operstate"
printf 'Iface\tDestination\tGateway\tFlags\nwlan0\t00000000\t0101A8C0\t0003\n' > "$T/st/route"
echo "wlan0     inet addr:<kindle-ip>  Bcast:<kindle-ip>" > "$T/st/ifcfg"
echo "HomeWiFi" > "$T/st/ssid"
: > "$T/st/hash"
run_status
grep -q '^lanip=192\.168\.1\.50$' "$T/st/x/ctl/status" || fail "Case A: lanip missing"
grep -q '^wificonn=1$' "$T/st/x/ctl/status" || fail "Case A: wificonn!=1"
grep -q '^ssid=HomeWiFi$' "$T/st/x/ctl/status" || fail "Case A: ssid missing"

# Case B: operstate=down 但残留旧 IP/SSID -> 不得报假在线
echo down > "$T/st/net/wlan0/operstate"
run_status
grep -q '^lanip=$' "$T/st/x/ctl/status" || fail "Case B: stale IP leaked when operstate=down"
grep -q '^wificonn=0$' "$T/st/x/ctl/status" || fail "Case B: wificonn!=0 when operstate=down"
grep -q '^ssid=$' "$T/st/x/ctl/status" || fail "Case B: stale ssid leaked when operstate=down"

# Case C: operstate=up + 残留 IP，但无默认路由 -> 不得报假在线
echo up > "$T/st/net/wlan0/operstate"
printf 'Iface\tDestination\tGateway\tFlags\nwlan0\t0001A8C0\t00000000\t0001\n' > "$T/st/route"
run_status
grep -q '^lanip=$' "$T/st/x/ctl/status" || fail "Case C: stale IP leaked without default route"
grep -q '^wificonn=0$' "$T/st/x/ctl/status" || fail "Case C: wificonn!=0 without default route"
grep -q '^ssid=$' "$T/st/x/ctl/status" || fail "Case C: stale ssid leaked without default route"

# Case D: 无效 / 链路本地 IP（0.* / 127.* / 169.254.*）-> 拒绝
printf 'Iface\tDestination\tGateway\tFlags\nwlan0\t00000000\t0101A8C0\t0003\n' > "$T/st/route"
for badip in 0.0.0.0 127.0.0.1 169.254.12.34; do
    echo "wlan0     inet addr:$badip  Bcast:169.254.255.255" > "$T/st/ifcfg"
    run_status
    grep -q '^lanip=$' "$T/st/x/ctl/status" || fail "Case D ($badip): invalid IP not rejected"
    grep -q '^wificonn=0$' "$T/st/x/ctl/status" || fail "Case D ($badip): wificonn!=0"
    grep -q '^ssid=$' "$T/st/x/ctl/status" || fail "Case D ($badip): stale ssid leaked"
done

# Case E: wifi=0（Wi-Fi 关着）-> 忽略 wlan0 残留 IP
echo 0 > "$T/st/ws"
echo "wlan0     inet addr:<kindle-ip>  Bcast:<kindle-ip>" > "$T/st/ifcfg"
run_status
grep -q '^lanip=$' "$T/st/x/ctl/status" || fail "Case E: wlan0 IP reported when wifi=0"
grep -q '^wificonn=0$' "$T/st/x/ctl/status" || fail "Case E: wificonn!=0 when wifi=0"
grep -q '^ssid=$' "$T/st/x/ctl/status" || fail "Case E: ssid leaked when wifi=0"

# Case F: iwgetid 为空时通过 lipc-hash-prop 回退；网卡在线、有地址和默认路由时不看 connected 字段
# （KPW5 连着时 wifid 也会写 no，面板就没有网络名，#841）；真的断网（没有默认路由）时旧名字照样不能漏出来
echo 1 > "$T/st/ws"
: > "$T/st/ssid"
printf 'connected = "yes"\nessid = "HashAP"\n' > "$T/st/hash"
run_status
grep -q '^wificonn=1$' "$T/st/x/ctl/status" || fail "Case F1: wificonn!=1"
grep -q '^ssid=HashAP$' "$T/st/x/ctl/status" || fail "Case F1: hash fallback ssid missing"
printf 'connected = "no"\nessid = "HashAP"\n' > "$T/st/hash"
run_status
grep -q '^ssid=HashAP$' "$T/st/x/ctl/status" || fail "Case F2: online but ssid missing because wifid says connected=no"
cp "$T/st/route" "$T/st/route.ok"
printf 'Iface\tDestination\tGateway\tFlags\nwlan0\t0001A8C0\t00000000\t0001\n' > "$T/st/route"
run_status
grep -q '^ssid=$' "$T/st/x/ctl/status" || fail "Case F3: disconnected hash ssid leaked"
mv "$T/st/route.ok" "$T/st/route"
pass "status.sh fake-connection filtering & wificonn reporting"

# 3. network.sh 假连接过滤、状态同步与唤醒一次性自愈单测
mkdir -p "$T/nw/w" "$T/nw/x/ctl" "$T/nw/bin" "$T/nw/net/wlan0"
cat > "$T/nw/bin/ip" <<'EOF'
#!/bin/sh
case "$*" in
    route*) cat "$NW_ROUTE" 2>/dev/null ;;
    *"addr show"*) cat "$NW_ADDR" 2>/dev/null ;;
esac
EOF
chmod +x "$T/nw/bin/ip"
(
    set +u
    PATH="$T/nw/bin:$PATH"
    W="$T/nw/w"; X="$T/nw/x"; LOG="$T/nw/log"
    NET_SYS="$T/nw/net"; NET_UPTIME="$T/nw/uptime"; NET_RESOLV="$T/nw/resolv"
    NW_ROUTE="$T/nw/route"; NW_ADDR="$T/nw/addr"
    export PATH W X LOG NET_SYS NET_UPTIME NET_RESOLV NW_ROUTE NW_ADDR
    : > "$LOG"; : > "$NET_RESOLV"; touch "$W/booted"
    echo 2 > "$NET_SYS/wlan0/ifindex"
    . "host/boot/lib/network.sh"
    t() { echo "$*" >> "$LOG"; }
    FROZEN=0
    net_frozen() { [ "$FROZEN" = 1 ]; }
    wifi_state() { echo 1; }
    status_write() { echo "called" >> "$T/nw/status.calls"; }
    net_heal_kick() { echo "$1" >> "$T/nw/kick.calls"; }
    : > "$T/nw/status.calls"; : > "$T/nw/kick.calls"

    # 3a: net_host_up 拒绝 operstate=down|dormant|notpresent 与 0.*/127.*/169.254.*
    echo "default via <kindle-ip> dev wlan0" > "$NW_ROUTE"
    echo "    inet <kindle-ip>/24 dev wlan0" > "$NW_ADDR"
    for st in down dormant notpresent; do
        echo "$st" > "$NET_SYS/wlan0/operstate"
        net_host_up && exit 11
    done
    echo "up" > "$NET_SYS/wlan0/operstate"
    for badip in 0.0.0.0/24 127.0.0.1/8 169.254.5.6/16; do
        echo "    inet $badip dev wlan0" > "$NW_ADDR"
        net_host_up && exit 12
    done
    echo "    inet <kindle-ip>/24 dev wlan0" > "$NW_ADDR"
    net_host_up || exit 13

    # 3b: 唤醒后 35s（60s 内）从在线掉成 none -> 同步 status_write + 触发一次 resume 自愈
    echo "wlan0 2 <kindle-ip>/24 <kindle-ip> " > "$W/net.sig"
    echo "100" > "$W/sleep.wake_up"
    echo "7" > "$W/wake.gen"
    echo "135.00 1.00" > "$NET_UPTIME"
    : > "$NW_ROUTE"
    net_watch_tick
    [ "$(wc -l < "$T/nw/status.calls" | tr -d ' ')" -ge 1 ] || exit 14
    [ "$(cat "$T/nw/kick.calls")" = "resume" ] || exit 15

    # 3c: 同一 wake.gen 下不再重复触发自愈
    echo "wlan0 2 <kindle-ip>/24 <kindle-ip> " > "$W/net.sig"
    net_watch_tick
    [ "$(wc -l < "$T/nw/kick.calls" | tr -d ' ')" = "1" ] || exit 16

    # 3d: 用户主动关 Wi-Fi (wifi.useroff) 时不触发自愈
    echo "8" > "$W/wake.gen"
    touch "$W/wifi.useroff"
    echo "wlan0 2 <kindle-ip>/24 <kindle-ip> " > "$W/net.sig"
    net_watch_tick
    [ "$(wc -l < "$T/nw/kick.calls" | tr -d ' ')" = "1" ] || exit 17
    rm -f "$W/wifi.useroff"

    # 3e: 超过 60s 窗口后断连不触发唤醒重连自愈
    echo "9" > "$W/wake.gen"
    echo "170.00 1.00" > "$NET_UPTIME"
    echo "wlan0 2 <kindle-ip>/24 <kindle-ip> " > "$W/net.sig"
    net_watch_tick
    [ "$(wc -l < "$T/nw/kick.calls" | tr -d ' ')" = "1" ] || exit 18

    # 3f: 冻结/屏保态不写 status 也不触发自愈
    echo "10" > "$W/wake.gen"
    echo "120.00 1.00" > "$NET_UPTIME"
    FROZEN=1
    sc_before=$(wc -l < "$T/nw/status.calls" | tr -d ' ')
    echo "wlan0 2 <kindle-ip>/24 <kindle-ip> " > "$W/net.sig"
    net_watch_tick
    sc_after=$(wc -l < "$T/nw/status.calls" | tr -d ' ')
    [ "$sc_before" = "$sc_after" ] || exit 19
    [ "$(wc -l < "$T/nw/kick.calls" | tr -d ' ')" = "1" ] || exit 20
    FROZEN=0

    # 3g: net_heal resume 恢复成功时刷新 status_write；wifi.useroff 跳过时也刷新 status_write
    net_slirp_dns() { :; }
    net_probe() { NP_OK=test; return 0; }
    NET_SETTLE_S=0
    echo "default via <kindle-ip> dev wlan0" > "$NW_ROUTE"
    echo "    inet <kindle-ip>/24 dev wlan0" > "$NW_ADDR"
    sc_before=$(wc -l < "$T/nw/status.calls" | tr -d ' ')
    net_heal resume
    sc_after=$(wc -l < "$T/nw/status.calls" | tr -d ' ')
    [ "$sc_after" -gt "$sc_before" ] || exit 21

    : > "$NW_ROUTE"
    touch "$W/wifi.useroff"
    sc_before=$(wc -l < "$T/nw/status.calls" | tr -d ' ')
    net_heal resume
    sc_after=$(wc -l < "$T/nw/status.calls" | tr -d ' ')
    [ "$sc_after" -gt "$sc_before" ] || exit 22
    rm -f "$W/wifi.useroff"
) || fail "network.sh unit test failed (rc=$?)"
pass "network.sh net_host_up, status sync & post-wake one-shot self-heal"

# 4. cmd.sh wifi_current 在关网/断网时不报残留 SSID，真实连接时正常返回
mkdir -p "$T/cm/bin"
cat > "$T/cm/bin/lipc-hash-prop" <<'EOF'
#!/bin/sh
printf 'connected = "yes"\nessid = "StaleAP"\n'
EOF
chmod +x "$T/cm/bin/lipc-hash-prop"
out_down=$(
    set +u
    PATH="$T/cm/bin:$PATH"
    . "host/boot/lib/cmd.sh"
    wifi_state() { echo 1; }
    net_host_up() { return 1; }
    wifi_current
)
[ -z "$out_down" ] || fail "cmd.sh wifi_current returned '$out_down' when net_host_up failed"
out_off=$(
    set +u
    PATH="$T/cm/bin:$PATH"
    . "host/boot/lib/cmd.sh"
    wifi_state() { echo 0; }
    net_host_up() { return 0; }
    wifi_current
)
[ -z "$out_off" ] || fail "cmd.sh wifi_current returned '$out_off' when wifi_state=0"
out_ok=$(
    set +u
    PATH="$T/cm/bin:$PATH"
    . "host/boot/lib/cmd.sh"
    wifi_state() { echo 1; }
    net_host_up() { return 0; }
    wifi_current
)
[ "$out_ok" = "StaleAP" ] || fail "cmd.sh wifi_current returned '$out_ok' when connected, want StaleAP"
pass "cmd.sh wifi_current guards stale SSID when off or disconnected"

# 5. sleep.sh 唤醒路径写入 wake.gen 与 sleep.wake_up
grep -q 'echo "\$_wk_gen" > "\$W/wake\.gen"' host/boot/lib/sleep.sh || fail "sleep.sh missing wake.gen update"
grep -q '> \$W/sleep\.wake_up' host/boot/lib/sleep.sh || fail "sleep.sh missing sleep.wake_up update"
pass "sleep.sh records wake.gen and sleep.wake_up on wake"

echo "ALL DAY19A MINI WIFI HEAL CHECKS PASSED"
