#!/bin/sh
# 完整版 #681：TIME_12_24=auto 时问 Kindle 的设置服务那一句不限时，Kindle 界面冻结着要等约 20 秒。Mini 的 settings_apply
# 早就只在改了 TIME_12_24 / TZ_OVERRIDE 时才调它，但开机完成和解冻两处也会走到：这一句同样限 2 秒，问不到就不改。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
sed -n '/^time_format_apply() {/,/^}/p' host/boot/lib/tz.sh > "$T/tf.sh"
grep 'lipc-get-prop com.lab126.kppsettings timeFormat' "$T/tf.sh" | grep -v '^ *#' | grep -q 'vd_timeout 2 lipc-get-prop' || F "the Kindle time-format query must go through vd_timeout 2"
mkdir -p "$T/sys/data"
mkdir -p "$T/bin"; printf '#!/bin/sh\necho "direct lipc" >> "$SYS/calls"\n' > "$T/bin/lipc-get-prop"; chmod +x "$T/bin/lipc-get-prop"
o=$( SYS="$T/sys" TIME_12_24=auto PATH="$T/bin:$PATH" sh -c '
    vd_timeout() { echo "tmo $*" >> "$SYS/calls"; echo 24; }
    adb_sh_t() { echo "adb $*" >> "$SYS/calls"; return 0; }
    t() { :; }
    . "$1"; time_format_apply; cat "$SYS/calls"' sh "$T/tf.sh" 2>&1 )
echo "$o" | grep -q '^tmo 2 lipc-get-prop com.lab126.kppsettings timeFormat$' || F "auto mode must ask through vd_timeout 2: [$o]"
echo "$o" | grep -q 'direct lipc' && F "auto mode still calls lipc without a limit"
echo "$o" | grep -q '^adb 20 settings put system time_12_24 24$' || F "the value from the Kindle must still be applied: [$o]"
grep -q 'if \[ "\$sa_tz_ch" = 1 \] && alive \$W/pid; then' host/boot/lib/settings.sh || F "settings_apply must keep the sa_tz_ch condition"
[ $fail = 0 ] && echo "=== timefmt_lipc_timeout_test: PASS ===" || { echo "=== timefmt_lipc_timeout_test: FAIL ==="; exit 1; }
