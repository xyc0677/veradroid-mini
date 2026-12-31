#!/bin/sh
# 诊断包里的蓝牙探测 bt-probe.txt（#604 #327：搜不到 BLE 翻页器时看不出卡在哪一步）。
# 用假的 lipc 命令跑 bt.sh 的 bt_diag：只读（不许调 lipc-set-prop）、不写设备地址和名字、属性有无判断对；三条线都接进了诊断收集。
cd "$(dirname "$0")/.." || exit 1
fail=0
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/w" "$T/x/ctl"
cat > "$T/bin/lipc-get-prop" <<'S'
#!/bin/sh
case "$2" in BTstate) echo 1 ;; isBtchRunning) echo 0 ;; esac
S
cat > "$T/bin/lipc-probe" <<'S'
#!/bin/sh
printf 'BTstate\tr\tInt\ntriggerBTscan\tw\tInt\nListPaired\trw\tHas\nListDiscovered\trw\tHas\nisBtchRunning\tr\tInt\n'
S
cat > "$T/bin/lipc-hash-prop" <<'S'
#!/bin/sh
cat >/dev/null
case "$2" in
    ListPaired) printf 'Device0 = {\n  Address = "AA:BB:CC:11:22:33"\n  Name = "SecretSpeaker"\n}\n' ;;
    ListDiscovered) printf 'Device0 = {\n  Address = "aa-bb-cc-44-55-66"\n  Name = "X"\n}\nDevice1 = {\n  Address = "AA:BB:CC:77:88:99"\n}\n' ;;
    *) exit 1 ;;
esac
S
cat > "$T/bin/lipc-set-prop" <<S
#!/bin/sh
echo called >> "$T/setprop.called"
S
chmod +x "$T/bin/"*
echo "state=done op=bond mac=AA:BB:CC:11:22:33 ok=1" > "$T/x/ctl/bt.result"
printf '%s\n' 'vdbtkeys: started' 'add /dev/input/event7 name="SecretSpeaker Pro" bus=0005 page-turner' 'paired aa-bb-cc-44-55-66 name=X1' > "$T/w/bt.log"
for l in mini; do
    out=$(PATH="$T/bin:$PATH" W="$T/w" X="$T/x" VD_BT_FORCE=1 sh -c '
        t() { :; }; alive() { return 1; }; vd_timeout() { shift; "$@"; }
        . "$1"; bt_diag' sh "host/boot/lib/bt.sh" 2>&1)
    chk() { echo "$out" | grep -q "$1" || { echo "FAIL($l): 没有 $1"; echo "$out" | sed 's/^/    /'; fail=1; }; }
    chk '^BTstate=1$'
    chk '^prop StartDiscovery=no$'
    chk '^prop StartLeDiscovery=no$'
    chk '^prop triggerBTscan=yes$'
    chk '^prop ListDiscovered=yes$'
    chk '^prop ListLeDiscovered=no$'
    chk '^props_total=5$'
    chk '^ListPaired devices=1$'
    chk '^ListDiscovered devices=2$'
    chk '^ListLeDiscovered devices=0$'
    chk 'state=done op=bond mac=AA:BB:CC:xx:xx:xx ok=1'
    chk 'vdbtkeys: started'
    chk 'name="<hidden>" bus=0005 page-turner'
    chk 'paired aa-bb-cc-xx-xx-xx name=<hidden>'
    # 脱敏规则的边角（走查 2.0.205b）：时间段和普通时间戳不动；名字带空格盖全；deviceName= 不算；由地址推出的 IPv6 盖掉；两个地址挨着都盖
    rd=$(printf '%s\n' 'window 12:34:56-12:35:57 ok' '[12:34:56 up=1.2] plain' 'paired 11-22-33-44-55-66 name=My Speaker Pro rssi=-40' 'result name=Tail Name Here' \
        'FBInk deviceName=Kindle PW deviceCodename=x' 'inet6 fe80::a2b3:c4ff:fed5:e6f7/64 scope link' 'two 11:22:33:44:55:66,AA:BB:CC:DD:EE:FF end' | sh -c '. "$1"; bt_redact' sh "host/boot/lib/bt.sh")
    want='window 12:34:56-12:35:57 ok
[12:34:56 up=1.2] plain
paired 11-22-33-xx-xx-xx name=<hidden> rssi=-40
result name=<hidden>
FBInk deviceName=Kindle PW deviceCodename=x
inet6 fe80::<hidden>/64 scope link
two 11:22:33:xx:xx:xx,AA:BB:CC:xx:xx:xx end'
    [ "$rd" = "$want" ] || { echo "FAIL($l): 脱敏边角不对："; echo "$rd" | sed 's/^/    /'; fail=1; }
    grep -q 'dmesg 2>/dev/null | bt_redact > \$d/kindle-dmesg.txt' "host/boot/lib/watchdog.sh" && grep -q 'bt_redact < "\$f" > "\$d/host-\$(basename \$f).txt"' "host/boot/lib/watchdog.sh" \
        || { echo "FAIL($l): 内核日志 / 系统消息进诊断包时没有过 bt_redact"; fail=1; }
    echo "$out" | grep -qi '11:22:33\|44-55-66\|77:88:99\|SecretSpeaker\|name=X1' && { echo "FAIL($l): 探测里写了设备地址 / 名字"; fail=1; }
    grep -q 'bt_redact < \$LOG > \$d/veradroid.log' "host/boot/lib/watchdog.sh" || { echo "FAIL($l): 主日志进诊断包时没有过 bt_redact"; fail=1; }
    [ -f "$T/setprop.called" ] && { echo "FAIL($l): 探测调了 lipc-set-prop（应当只读）"; fail=1; }
    # 没有蓝牙栈的机型：一行说明，不调 lipc 列表
    out2=$(PATH="$T/bin:$PATH" W="$T/w" X="$T/x" sh -c '
        t() { :; }; alive() { return 1; }; vd_timeout() { shift; "$@"; }
        . "$1"; bt_supported() { return 1; }; bt_diag' sh "host/boot/lib/bt.sh" 2>&1)
    [ "$out2" = "bluetooth: no Kindle bluetooth stack on this device" ] || { echo "FAIL($l): 没有蓝牙栈时输出不对：$out2"; fail=1; }
    n=$(grep -c 'type bt_diag >/dev/null 2>&1 && bt_diag > \$d/bt-probe.txt' "host/boot/lib/watchdog.sh")
    [ "$n" = 1 ] || { echo "FAIL: host/boot/lib/watchdog.sh 没有采集 bt-probe.txt（$n 处）"; fail=1; }
    sh -n "host/boot/lib/bt.sh" || fail=1
done
[ "$fail" = 0 ] && echo "diag-bt-probe-test: PASS"
exit $fail
