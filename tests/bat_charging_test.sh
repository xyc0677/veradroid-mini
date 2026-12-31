#!/bin/sh
# bat_charging：先读内核的电池状态（不起进程），读不准才问电源服务
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
for E in host/boot/lib/energy.sh host/pw6/boot/lib/energy.sh host/k49/boot/lib/energy.sh host/legacy/boot/lib/energy.sh; do
    [ -f "$E" ] || continue
    T=$(mktemp -d); mkdir -p $T/ps/bat $T/ps/usb $T/bin
    printf '#!/bin/sh\necho called >> %s/lipc.calls\necho "${LIPC_ANS:-0}"\n' "$T" > $T/bin/lipc-get-prop; chmod +x $T/bin/lipc-get-prop
    { echo 'vd_timeout() { shift; "$@"; }'; sed -n '/^bat_charging() {/,/^}/p' "$E"; } > $T/f.sh
    run() { rm -f $T/lipc.calls; PATH=$T/bin:$PATH VD_PS_DIR=$T/ps LIPC_ANS=$2 sh -c ". $T/f.sh; bat_charging"; r=$?; c=0; [ -f $T/lipc.calls ] && c=1; echo "$r$c"; }
    echo Discharging > $T/ps/bat/status
    [ "$(run x 1)" = 10 ] && ok "$E: Discharging -> not charging, power service not asked" || bad "$E: Discharging: $(run x 1)"
    echo Charging > $T/ps/bat/status
    [ "$(run x 0)" = 00 ] && ok "$E: Charging -> charging, power service not asked" || bad "$E: Charging: $(run x 0)"
    echo Full > $T/ps/bat/status
    [ "$(run x 0)" = 00 ] && ok "$E: Full -> counts as plugged in" || bad "$E: Full: $(run x 0)"
    echo "Not charging" > $T/ps/bat/status
    [ "$(run x 1)" = 01 ] && ok "$E: Not charging -> asks the power service (says 1)" || bad "$E: Not charging/1: $(run x 1)"
    [ "$(run x 0)" = 11 ] && ok "$E: Not charging -> asks the power service (says 0)" || bad "$E: Not charging/0: $(run x 0)"
    rm -f $T/ps/bat/status
    [ "$(run x 1)" = 01 ] && ok "$E: no status file -> asks the power service" || bad "$E: no file: $(run x 1)"
    rm -rf $T
done
[ $fail = 0 ] && echo "bat-charging-test: PASS" || { echo "bat-charging-test: FAIL"; exit 1; }
