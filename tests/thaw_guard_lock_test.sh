#!/bin/sh
# 看门狗 wd_thaw_guard：正在进屏保（sleep_apply 拿着 sleep.lock，刚冻好还没写 saver_frozen）时不解冻；锁是残留的（超过 15 秒）或没有锁照旧解冻
cd "$(dirname "$0")/.." || exit 1
fail=0; is() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: [$2] != [$3]"; fail=1; fi; }
T=$(mktemp -d) || exit 1; W=$T/w; X=$W/kfb; FZ=$T/fz; mkdir -p "$W" "$X/ctl"
sed -n '/^wd_thaw_guard() {/,/^}/p' host/boot/lib/watchdog.sh > "$T/f.sh"; . "$T/f.sh"
rd() { :; }; fis() { return 1; }; t() { :; }; wd_np_alive() { return 1; }; epd_send() { :; }
freezer_state() { echo FROZEN; }; android_thaw() { echo x >> "$T/thaw"; }; stat() { echo $(($(date +%s) - AGE)); }
n() { [ -f "$T/thaw" ] && grep -c x "$T/thaw" || echo 0; }
mkdir "$W/sleep.lock"; AGE=1; wd_thaw_guard; is "锁是新的：不动" "$(n)" 0
AGE=60; wd_thaw_guard; is "锁是残留的：解冻" "$(n)" 1
rmdir "$W/sleep.lock"; wd_thaw_guard; is "没有锁：解冻" "$(n)" 2
: > "$W/saver_frozen"; wd_thaw_guard; is "屏保冻着：不动" "$(n)" 2
rm -rf "$T"; exit $fail
