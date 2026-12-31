#!/bin/sh
# Regression tests for #505 (freeze-return power/hang) & #506 (PW3 exit index rebuild)
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail=0
ok() { printf '  ok   %s\n' "$1"; }
ng() { printf '  FAIL %s\n' "$1"; fail=$((fail + 1)); }

# 1. Syntax check all touched scripts
for f in host/boot/lib/common.sh host/boot/lib/watchdog.sh host/boot/lib/sleep.sh host/boot/lib/nativepanel.sh host/boot/lib/framework.sh host/boot/stop.sh; do
    if sh -n "$ROOT/$f" 2>/dev/null; then
        ok "sh -n $f"
    else
        ng "sh -n $f"
    fi
done

# 2. power_state_restore & userstore_check freeze (#505)
T2="$TMP/t2"
mkdir -p "$T2/w" "$T2/vd" "$T2/sys" "$T2/bin" "$T2/proc" "$T2/cpu/cpu0/cpufreq"
printf '1\n' > "$T2/pss"
printf 'performance\n' > "$T2/cpu/cpu0/cpufreq/scaling_governor"
printf 'ondemand powersave performance\n' > "$T2/cpu/cpu0/cpufreq/scaling_available_governors"
printf '0.00 0.00\n' > "$T2/proc/uptime"
: > "$T2/proc/mounts"

cat > "$T2/bin/lipc-get-prop" <<EOF
#!/bin/sh
if [ "\$1" = "com.lab126.powerd" ] && [ "\$2" = "preventScreenSaver" ]; then
    cat "$T2/pss"
fi
EOF
cat > "$T2/bin/lipc-set-prop" <<EOF
#!/bin/sh
[ "\$1" = "-i" ] && shift
if [ "\$1" = "com.lab126.powerd" ] && [ "\$2" = "preventScreenSaver" ]; then
    printf '%s\n' "\$3" > "$T2/pss"
fi
EOF
chmod +x "$T2/bin/lipc-get-prop" "$T2/bin/lipc-set-prop"

(
    PATH="$T2/bin:$PATH"
    UC_PROC="$T2/proc"; UC_CPUFREQ_DIR="$T2/cpu"; UC_SSH_KEEPAWAKE="$T2/no-ssh"
    UC_WAKE_LOCK="$T2/no-wl"
    . "$ROOT/host/boot/lib/common.sh"
    W="$T2/w"; VD="$T2/vd"; SYS="$T2/sys"; LOG="$T2/log"
    t() { printf '%s\n' "$*" >> "$LOG"; }

    # Case 2a: power_state_restore with compile.pss=0
    printf '0\n' > "$W/compile.pss"
    printf '1\n' > "$T2/pss"
    power_state_restore freeze
    [ "$(cat "$T2/pss")" = "0" ] && [ ! -f "$W/compile.pss" ] || exit 11

    # Case 2b: power_state_restore without compile.pss clears stale pss=1
    printf '1\n' > "$T2/pss"
    power_state_restore freeze
    [ "$(cat "$T2/pss")" = "0" ] || exit 12

    # Case 2c: userstore_check freeze repairs pss=1 and cpufreq=performance
    printf '1\n' > "$T2/pss"
    printf 'performance\n' > "$T2/cpu/cpu0/cpufreq/scaling_governor"
    userstore_check freeze
    [ "$(cat "$T2/pss")" = "0" ] || exit 13
    [ "$(cat "$T2/cpu/cpu0/cpufreq/scaling_governor")" = "ondemand" ] || exit 14
    grep -q 'preventScreenSaver=1->0' "$VD/last-stop.log" || exit 15
    grep -q 'cpufreq(cpu0)=performance->ondemand' "$VD/last-stop.log" || exit 16
) && ok "power_state_restore & userstore_check freeze repair pss/cpufreq" \
  || ng "power_state_restore & userstore_check freeze repair pss/cpufreq"

# 3. do_exit freeze branch stops vdd/vdmemd/compile/aot/afterboot/minipanel/netheal & calls power_state_restore
if grep -q 'vdd_stop' "$ROOT/host/boot/lib/watchdog.sh" \
    && grep -q 'vdmemd.pid' "$ROOT/host/boot/lib/watchdog.sh" \
    && grep -q 'compile aot afterboot boot single_app.relaunch minipanel' "$ROOT/host/boot/lib/watchdog.sh" \
    && grep -q 'power_state_restore freeze' "$ROOT/host/boot/lib/watchdog.sh" \
    && grep -q 'rm -f \$W/boot.boost' "$ROOT/host/boot/lib/watchdog.sh"; then
    ok "do_exit freeze cleans background daemons, boot.boost, and power state"
else
    ng "do_exit freeze missing daemon/power cleanup"
fi

# 4. sleep_watch_stop removes sleep.pid before killing parent/children; sleep_wifi_restore checks frozen
if awk '/^sleep_watch_stop\(\)/,/^}/' "$ROOT/host/boot/lib/sleep.sh" | awk '
    /rm -f \$W\/sleep\.pid/ { r=NR }
    /kill "\$sp"/ { k=NR }
    END { exit !(r > 0 && k > 0 && r < k) }
'; then
    ok "sleep_watch_stop removes sleep.pid before killing sleep_watch"
else
    ng "sleep_watch_stop race order"
fi

if awk '/^sleep_wifi_restore\(\)/,/^}/' "$ROOT/host/boot/lib/sleep.sh" | grep -q 'frozen'; then
    ok "sleep_wifi_restore exits early when frozen"
else
    ng "sleep_wifi_restore missing frozen guard"
fi

# 5. nativepanel _np_cleanup guards frozen & exiting; stop.sh cleans minipanel
if awk '/_np_cleanup\(\)/,/^        \}/' "$ROOT/host/boot/lib/nativepanel.sh" | grep -q 'W/frozen' \
    && awk '/_np_cleanup\(\)/,/^        \}/' "$ROOT/host/boot/lib/nativepanel.sh" | grep -q 'W/exiting' \
    && grep -q 'single_app.relaunch minipanel' "$ROOT/host/boot/stop.sh"; then
    ok "nativepanel _np_cleanup guards frozen/exiting and stop.sh cleans minipanel"
else
    ng "nativepanel _np_cleanup or stop.sh minipanel cleanup"
fi

# 6. fw_docs_rescan (#506): no spurious doFullScan on dm0 != dm1 or crash/tmp removal
T6="$TMP/t6"
mkdir -p "$T6/base/documents/book1.sdr" "$T6/w" "$T6/bin" "$T6/vd" "$T6/sys"
printf 'hello\n' > "$T6/base/documents/book1.azw3"
printf 'sdr\n' > "$T6/base/documents/book1.sdr/book1.apnx"
: > "$T6/lipc.log"

cat > "$T6/bin/lipc-set-prop" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$T6/lipc.log"
EOF
chmod +x "$T6/bin/lipc-set-prop"

(
    PATH="$T6/bin:$PATH"
    W="$T6/w"; VD="$T6/vd"; SYS="$T6/sys"; FW_DOCS_BASE="$T6/base"
    . "$ROOT/host/boot/lib/framework.sh"
    t() { :; }

    # Case 6a: dm0 != dm1 (e.g. .sdr touched) with no real book change -> NO doFullScan, NO reScanFile
    : > "$W/docs.mark"
    printf 'documents/book1.azw3\n' > "$W/docs.list"
    : > "$T6/lipc.log"
    fw_docs_rescan "$W" "1000" "1050"
    [ ! -s "$T6/lipc.log" ] || exit 21

    # Case 6b: crash dump & .tmp in docs.list removed -> NO doFullScan
    : > "$W/docs.mark"
    printf 'documents/book1.azw3\ndocuments/KPPMainAppV2_123_v1_crash_Dec_20_10.00.00_2026.tgz\ndocuments/temp.tmp\n' > "$W/docs.list"
    : > "$T6/lipc.log"
    fw_docs_rescan "$W" "1000" "1050"
    [ ! -s "$T6/lipc.log" ] || exit 22

    # Case 6c: real new book added (same mtime as docs.mark, vfat 2s boundary) -> reScanFile only, NO doFullScan
    printf 'newbook\n' > "$T6/base/documents/book2.epub"
    touch -r "$T6/base/documents/book2.epub" "$W/docs.mark"
    printf 'documents/book1.azw3\n' > "$W/docs.list"
    : > "$T6/lipc.log"
    fw_docs_rescan "$W" "1000" "1050"
    grep -q 'reScanFile /mnt/us/documents/book2.epub' "$T6/lipc.log" || exit 23
    ! grep -q 'doFullScan' "$T6/lipc.log" || exit 24

    # Case 6d: single real book deleted -> per-file reScanFile only, NO doFullScan (#538)
    rm -f "$T6/base/documents/book2.epub"
    : > "$W/docs.mark"
    printf 'documents/book1.azw3\ndocuments/book2.epub\n' > "$W/docs.list"
    : > "$T6/lipc.log"
    fw_docs_rescan "$W" "1000" "1050"
    grep -q 'reScanFile /mnt/us/documents/book2.epub' "$T6/lipc.log" || exit 25
    ! grep -q 'doFullScan' "$T6/lipc.log" || exit 26
) && ok "fw_docs_rescan prevents spurious doFullScan (#506)" \
  || ng "fw_docs_rescan #506 test failed"

# 7. launcher_ensure persists launcher-icon.tried under $VD
if grep -q '_li_f="\$VD/launcher-icon.tried"' "$ROOT/host/boot/lib/framework.sh"; then
    ok "launcher_ensure persists launcher-icon.tried under \$VD"
else
    ng "launcher_ensure launcher-icon.tried path"
fi

[ "$fail" -eq 0 ] && { echo "ALL PASSED"; exit 0; }
echo "FAILED: $fail"
exit 1
