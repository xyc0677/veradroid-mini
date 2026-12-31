#!/bin/sh
# “回 Kindle 更快”（KINDLE_UI=freeze / keep）：低内存机型上书库程序不停；前台应用反复 ANR 自动退回默认；重新选一次清标记
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
T=$(mktemp -d); mkdir -p $T/sys/data/system/dropbox $T/fwd $T/w
{ echo 't() { :; }'; grep -E '^(fis|rd)\(\) \{' host/boot/lib/memkeep.sh; sed -n '/^kui_park_ok() {/,/^}/p;/^kindle_ui_mode() {/,/^}/p' host/boot/lib/settings.sh; sed -n '/^kui_fast_watch() {/,/^}/p' host/boot/lib/memkeep.sh; } > $T/f.sh
mode() { # $1 KINDLE_UI  $2 lowmem(0 是低内存)  -> 模式
    printf "MemTotal: 500000 kB\n" > $T/meminfo; SYS=$T/sys KINDLE_UI=$1 LOW=$2 KUI_CG_ROOT=$T/nocg VD_MEMINFO=$T/meminfo sh -c "lowmem() { return \$LOW; }; single_app_active() { return 1; }; . $T/f.sh; kindle_ui_mode"; }
[ "$(mode freeze 0)" = freeze ] && ok "low memory, user picked fast: freeze" || bad "freeze not honoured: $(mode freeze 0)"
[ "$(mode auto 0)" = stop ] && ok "low memory, default (no memory cgroup): stop" || bad "default changed: $(mode auto 0)"
: > $T/sys/kui-fast.bad
[ "$(mode freeze 0)" = stop ] && ok "marked as too heavy: back to the default way" || bad "bad mark ignored: $(mode freeze 0)"
[ "$(mode freeze 1)" = freeze ] && ok "not a low-memory device: the mark does not apply" || bad "mark applied on a big device: $(mode freeze 1)"
rm -f $T/sys/kui-fast.bad
# 自动退回：进 Android 以后的 ANR 满 2 次才记
watch() { SYS=$T/sys FWD=$T/fwd W=$T/w KINDLE_UI=$1 sh -c "lowmem() { return 0; }; . $T/f.sh; kui_fast_watch"; }
echo freeze > $T/fwd/mode; sleep 1
: > "$T/sys/data/system/dropbox/data_app_anr@1.txt"; watch freeze
[ -f $T/sys/kui-fast.bad ] && bad "one ANR already marks the device" || ok "one ANR: nothing yet"
: > "$T/sys/data/system/dropbox/data_app_anr@2.txt"; watch freeze
[ -f $T/sys/kui-fast.bad ] && ok "two ANRs: marked, default way from the next start" || bad "two ANRs did not mark"
rm -f $T/sys/kui-fast.bad; watch auto
[ -f $T/sys/kui-fast.bad ] && bad "marks even when the user did not pick fast" || ok "default setting: never marks"
rm -rf $T
grep -q '_fw_fast' host/boot/lib/framework.sh && grep -q '\[ "\$_fw_fast" = 0 \]' host/boot/lib/framework.sh && ok "library app is kept when the user picked fast" || bad "library app still stopped"
grep -q "KINDLE_UI=' \"\$sfile.upd\" 2>/dev/null && rm -f \"\$SYS/kui-fast.bad\"" host/boot/lib/settings.sh && ok "picking again clears the mark" || bad "mark is never cleared"
grep -q 'kui_fast_watch' host/boot/lib/watchdog.sh && ok "watchdog calls the check" || bad "watchdog does not call it"
grep -q '"freeze" : "default"' android/MiniStub/src/com/veradroid/mini/MiniPanelActivity.java && ok "panel writes freeze" || bad "panel value"
[ $fail = 0 ] && echo "kui_fast_test: PASS" || { echo "kui_fast_test: FAIL"; exit 1; }
