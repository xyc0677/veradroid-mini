#!/bin/sh
# Linux 上有 /proc：真机里 fork 出来的子进程命令行是 veradroid.sh，这里带上这个名字，case 8 的第二条才认得出第一个面板
[ "$1" = veradroid.sh ] || exec sh "$0" veradroid.sh
# Unit tests for Mini native panel open/fallback/lock cleanup + top-edge trigger band (FB #455)
set -e
cd "$(dirname "$0")/.." || exit 2

for f in host/boot/lib/nativepanel.sh host/boot/lib/settings.sh host/boot/lib/input.sh host/boot/stop.sh; do
    sh -n "$f" || { echo "FAIL: sh -n $f"; exit 1; }
done

T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

VD="$T/vd"; SYS="$T/sys"; W="$T/w"; X="$W/kfb"; LOG="$T/veradroid.log"
mkdir -p "$VD/bin" "$SYS" "$X/ctl"
: > "$LOG"

# Stub vdminipanel controlled by $T/mode (ok | fail | hang)
cat > "$VD/bin/vdminipanel" <<'EOF'
#!/bin/sh
m=$(cat "$TT/mode" 2>/dev/null || echo ok)
case "$m" in
    ok)   echo "panel closed ok"; exit 0 ;;
    fail) echo "vdminipanel: fbink_init failed" >&2; exit 1 ;;
    hang) exec sleep 10 ;;
    panel) exec sleep 10 ;;
esac
EOF
chmod +x "$VD/bin/vdminipanel"
TT="$T"; export TT

. host/boot/lib/nativepanel.sh
t() { echo "$*"; }
native_panel_touch() { echo "/dev/null"; }
native_panel_has_warm() { return 1; }
native_panel_rot() { :; }
epd_send() { echo "$*" >> "$T/epd.calls"; }
android_panel_open() { echo "fallback" >> "$T/android.calls"; }
vd_timeout() {
    _vt=$1; shift
    "$@" & _vp=$!
    ( sleep "$_vt"; kill -9 "$_vp" 2>/dev/null ) </dev/null >/dev/null 2>&1 & _vk=$!
    wait "$_vp" 2>/dev/null; _rc=$?
    kill "$_vk" 2>/dev/null; wait "$_vk" 2>/dev/null || true
    return "$_rc"
}
echo 1 > "$X/native-panel"

# Case 1: Stale minipanel.pid (dead pid) does not block open; normal exit cleans ctl/sleep & pid and sends FULL
echo 999999 > "$W/minipanel.pid"
echo ok > "$T/mode"
: > "$T/epd.calls"; : > "$T/android.calls"; : > "$LOG"
native_panel_open
sleep 1
[ ! -f "$W/minipanel.pid" ] || { echo "FAIL: case 1 minipanel.pid leaked"; exit 1; }
[ ! -f "$X/ctl/sleep" ] || { echo "FAIL: case 1 ctl/sleep leaked"; exit 1; }
grep -q '^FULL$' "$T/epd.calls" || { echo "FAIL: case 1 did not send epd FULL"; exit 1; }
grep -q 'nativepanel: panel closed ok (rc=0)' "$LOG" || { echo "FAIL: case 1 log swallowed"; exit 1; }
echo "ok case 1: normal open/close cleans state, sends FULL, logs to \$LOG"

# Case 2: vdminipanel fails immediately -> cleans minipanel.pid & ctl/sleep, falls back to android_panel_open, logs error
echo fail > "$T/mode"
: > "$T/epd.calls"; : > "$T/android.calls"; : > "$LOG"
native_panel_open
sleep 1
[ ! -f "$W/minipanel.pid" ] || { echo "FAIL: case 2 minipanel.pid leaked after fast fail"; exit 1; }
[ ! -f "$X/ctl/sleep" ] || { echo "FAIL: case 2 ctl/sleep leaked after fail"; exit 1; }
grep -q '^fallback$' "$T/android.calls" || { echo "FAIL: case 2 did not fall back to android_panel_open"; exit 1; }
grep -q 'fbink_init failed (rc=1)' "$LOG" || { echo "FAIL: case 2 failure log missing"; exit 1; }
echo "ok case 2: fast failure cleans lock/sleep and falls back to MiniPanelActivity"

# Case 3: vdminipanel hangs -> vd_timeout kills it, cleans lock/sleep, falls back to android_panel_open
echo hang > "$T/mode"
: > "$T/android.calls"; : > "$LOG"
NATIVE_PANEL_TIMEOUT=1
# override hard timeout via short wrapper (NATIVE_PANEL_TIMEOUT=1 -> hard=6; test with custom vd_timeout 1s)
vd_timeout() {
    shift
    "$@" & _vp=$!
    ( sleep 1; kill -9 "$_vp" 2>/dev/null ) </dev/null >/dev/null 2>&1 & _vk=$!
    wait "$_vp" 2>/dev/null; _rc=$?
    kill "$_vk" 2>/dev/null; wait "$_vk" 2>/dev/null || true
    return "$_rc"
}
native_panel_open
sleep 2
[ ! -f "$W/minipanel.pid" ] || { echo "FAIL: case 3 minipanel.pid leaked after hang"; exit 1; }
[ ! -f "$X/ctl/sleep" ] || { echo "FAIL: case 3 ctl/sleep leaked after hang"; exit 1; }
grep -q '^fallback$' "$T/android.calls" || { echo "FAIL: case 3 hang did not fall back to android_panel_open"; exit 1; }
echo "ok case 3: hung vdminipanel is timed out and falls back cleanly"

# Case 5（#625）：面板还开着，占屏锁被别处删了（显示桥已经把页面画回来）：守护在 1–2 秒内记一行、结束面板进程，
# 不退回完整面板，补一次整屏刷新；pid 文件清掉，下一次下拉能重新开
echo panel > "$T/mode"
: > "$T/android.calls"; : > "$T/epd.calls"; : > "$LOG"
NATIVE_PANEL_TIMEOUT=15
vd_timeout() { shift; "$@"; }
native_panel_kill() { echo killed >> "$T/kill.calls"; for _k in $(cat "$T/panel.pids" 2>/dev/null); do kill -9 "$_k" 2>/dev/null; done; return 0; }
cat > "$VD/bin/vdminipanel" <<'EOS'
#!/bin/sh
echo $$ >> "$TT/panel.pids"
exec sleep 10
EOS
chmod +x "$VD/bin/vdminipanel"
: > "$T/panel.pids"; : > "$T/kill.calls"
native_panel_open
sleep 1
[ -f "$X/ctl/sleep" ] && [ -f "$W/minipanel.pid" ] || { echo "FAIL: case 5 panel did not open"; exit 1; }
grep -q 'nativepanel: open (touch' "$LOG" || { echo "FAIL: case 5 no open line in the log"; exit 1; }
# 开着时再下拉：不开第二个、记一行（判断靠 /proc/PID/cmdline 里有 veradroid.sh，测试进程不是这个名字，这里只做静态检查）
grep -q 'pull-down ignored, the panel is already open' host/boot/lib/nativepanel.sh || { echo "FAIL: case 5 second pull-down not logged"; exit 1; }
rm -f "$X/ctl/sleep"            # 别处删了锁
sleep 3
grep -q 'ctl/sleep was removed .* after the panel opened' "$LOG" || { echo "FAIL: case 5 lost lock not logged"; cat "$LOG"; exit 1; }
grep -q '^killed$' "$T/kill.calls" || { echo "FAIL: case 5 panel not closed after the lock was lost"; exit 1; }
[ ! -f "$W/minipanel.pid" ] || { echo "FAIL: case 5 minipanel.pid leaked"; exit 1; }
[ ! -f "$W/minipanel.lost" ] || { echo "FAIL: case 5 minipanel.lost leaked"; exit 1; }
[ ! -s "$T/android.calls" ] || { echo "FAIL: case 5 fell back to the full panel"; exit 1; }
grep -q '^FULL$' "$T/epd.calls" || { echo "FAIL: case 5 no FULL after the panel was closed"; exit 1; }
grep -q 'closed because its screen lock was lost' "$LOG" || { echo "FAIL: case 5 close reason not logged"; exit 1; }
echo "ok case 5: a lost screen lock closes the panel within seconds, logged, no fallback"

# Case 6：点“完整面板”是正常交接（minipanel.toandroid）：守护不动面板、不记“锁丢了”
: > "$T/android.calls"; : > "$T/epd.calls"; : > "$LOG"; : > "$T/panel.pids"; : > "$T/kill.calls"
native_panel_open
sleep 1
: > "$W/minipanel.toandroid"; rm -f "$X/ctl/sleep"
sleep 2
[ ! -s "$T/kill.calls" ] || { echo "FAIL: case 6 guard killed the panel during the hand-over to the full panel"; exit 1; }
grep -q 'ctl/sleep was removed' "$LOG" && { echo "FAIL: case 6 hand-over logged as a lost lock"; exit 1; }
for _k in $(cat "$T/panel.pids"); do kill -9 "$_k" 2>/dev/null; done
sleep 1
echo "ok case 6: the hand-over to the full panel is not treated as a lost lock"

# Case 7：pid 文件指着一个 cmdline 为空的进程（僵尸 / 内核线程）不算开着（静态检查：匹配里不再有空串）
grep -q '""|\*veradroid.sh\*' host/boot/lib/nativepanel.sh && { echo "FAIL: case 7 an empty cmdline still counts as an open panel"; exit 1; }
echo "ok case 7: an empty cmdline no longer blocks pull-down"

# Case 8（走查 12-24，B）：两条 panel 命令挨着处理——第一条的子进程还没写 pid 时第二条不能再起一个面板。
# 占位靠 /proc/uptime 的时间；没有 /proc 的机器（Mac）上只做静态检查
: > "$T/android.calls"; : > "$T/epd.calls"; : > "$LOG"; : > "$T/panel.pids"; : > "$T/kill.calls"
rm -f "$W/minipanel.pid" "$W/minipanel.starting"
if [ -r /proc/uptime ]; then
    native_panel_open; native_panel_open > "$T/out2" 2>&1     # 第二条在监听自己的 shell 里返回，那一行写在它的标准输出上
    sleep 1
    [ "$(grep -c . "$T/panel.pids")" = 1 ] || { echo "FAIL: case 8 two panels were started ($(grep -c . "$T/panel.pids"))"; exit 1; }
    grep -q 'pull-down ignored, a panel is just starting' "$T/out2" || { echo "FAIL: case 8 second command not logged"; cat "$T/out2"; exit 1; }
    [ ! -f "$W/minipanel.starting" ] || { echo "FAIL: case 8 minipanel.starting leaked"; exit 1; }
    [ ! -s "$T/android.calls" ] || { echo "FAIL: case 8 fell back to the full panel"; exit 1; }
    for _k in $(cat "$T/panel.pids"); do kill -9 "$_k" 2>/dev/null; done
    sleep 1
    # 残留的占位（超过 5 秒）不挡下拉
    read -r _u _ < /proc/uptime; echo "$(( ${_u%%.*} - 30 ))" > "$W/minipanel.starting"
    : > "$T/panel.pids"
    native_panel_open
    sleep 1
    [ "$(grep -c . "$T/panel.pids")" = 1 ] || { echo "FAIL: case 8 a stale minipanel.starting blocked pull-down"; exit 1; }
    for _k in $(cat "$T/panel.pids"); do kill -9 "$_k" 2>/dev/null; done
    sleep 1
    echo "ok case 8: a second panel command right behind the first starts no second panel; a stale marker does not block"
else
    grep -q 'a panel is just starting' host/boot/lib/nativepanel.sh && grep -q 'rm -f "\$W/minipanel.starting"' host/boot/lib/nativepanel.sh \
        || { echo "FAIL: case 8 no start marker in nativepanel.sh"; exit 1; }
    echo "ok case 8: start marker present (static check, no /proc here)"
fi
# 占不到触摸而另一个面板在：不退回完整面板；面板丢了锁再下拉：先结束旧的（静态检查）
grep -q 'another panel holds the touch, not falling back' host/boot/lib/nativepanel.sh || { echo "FAIL: case 8 EVIOCGRAB fallback guard missing"; exit 1; }
grep -q 'has lost its screen lock, closing it and opening a new one' host/boot/lib/nativepanel.sh || { echo "FAIL: case 8 lost-lock reopen missing"; exit 1; }

# Case 9（走查 12-24，C）：回 Kindle 时连子进程一起结束看门狗等，但不能带上被看门狗重启过的触摸程序 / 显示桥 / 蓝牙桥
grep -q 'for f in input epd bt; do' host/boot/lib/watchdog.sh && grep -q 'case "\$de_keep" in \*" \$de_c "\*) continue ;; esac' host/boot/lib/watchdog.sh \
    && grep -q 'case "\$de_keep" in \*" \$de_cc "\*) continue ;; esac' host/boot/lib/watchdog.sh \
    || { echo "FAIL: case 9 do_exit does not spare the restarted touch front end / display bridge"; exit 1; }
sh -n host/boot/lib/watchdog.sh || { echo "FAIL: case 9 watchdog.sh syntax"; exit 1; }
echo "ok case 9: do_exit spares input / epd / bt when killing the watchdog's children"

# Case 4: Static checks for stop.sh cleanup, settings_publish NATIVE_PANEL, and top-edge band
grep -q '\$W/minipanel\.pid' host/boot/stop.sh || { echo "FAIL: stop.sh missing minipanel.pid cleanup"; exit 1; }
grep -q 'NATIVE_PANEL' host/boot/lib/settings.sh || { echo "FAIL: settings.sh missing NATIVE_PANEL publish"; exit 1; }
grep -q 'ge_top=\${TOUCH_EDGE_TOP_PX:-\$((ge + ge / 2))}' host/boot/lib/input.sh || { echo "FAIL: input.sh ge_top not widened to 1.5x ge"; exit 1; }
echo "ok case 4: stop.sh / settings.sh / input.sh invariants passed"

echo "PASS native_panel"
