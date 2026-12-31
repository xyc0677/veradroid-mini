#!/bin/sh
# Unit tests for Mini timing.log cross-sleep switch outlier filtering & tr Broken pipe suppression
set -e
cd "$(dirname "$0")/.." || exit 2

sh -n host/boot/lib/watchdog.sh host/boot/lib/sleep.sh host/boot/lib/appslim.sh host/boot/lib/afterboot.sh host/boot/lib/saver.sh host/boot/lib/webadmin.sh
grep -q 'rm -f \$W/tm\.pend' host/boot/lib/sleep.sh || { echo "FAIL: sleep.sh saver does not clear tm.pend"; exit 1; }
grep -q "tr -d '\\\\r' 2>/dev/null | sed -n" host/boot/lib/appslim.sh || { echo "FAIL: appslim.sh tr not silenced"; exit 1; }
grep -q "tr -d '\\\\r' 2>/dev/null | sed -n" host/boot/lib/afterboot.sh || { echo "FAIL: afterboot.sh tr not silenced"; exit 1; }

T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

(
    W="$T/w"; X="$W/kfb"; SYS="$T/sys"
    mkdir -p "$W" "$X" "$SYS"
    touch "$W/booted"
    : > "$T/tm.out"
    . host/boot/lib/watchdog.sh
    TM_NOW=1050000
    tm_now() { TM_NOW=1050000; }
    tm_put() { echo "$1 $2 $3" >> "$T/tm.out"; }
    pidof() { return 0; }
    adb_sh_t() {
        cat <<'EOF'
1050.00 0.00
  Hist #0: ActivityRecord{aaa u0 com.tencent.weread.eink/.MainActivity t1}
    lastVisibleTime=-14s401ms nowVisible=true
  Hist #1: ActivityRecord{bbb u0 com.example.fast/.MainActivity t2}
    lastVisibleTime=-18s800ms nowVisible=true
1050.00 0.00
EOF
    }
    printf '100000 com.tencent.weread.eink switch\n1030000 com.example.fast switch\n' > "$W/tm.pend"
    tm_app_check
    grep -q 'com.tencent.weread.eink' "$T/tm.out" && { echo "FAIL: cross-sleep 935599ms switch was not filtered"; exit 1; }
    grep -q '^switch 1200 com.example.fast ' "$T/tm.out" || { echo "FAIL: normal 1200ms switch missing: $(cat "$T/tm.out")"; exit 1; }
)
echo "PASS timing_and_tr"
