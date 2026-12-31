#!/bin/sh
# Unit tests for TOPIC #83: charging idle sleep guard (input.pid + epd.log) & charging wake deadlock break
set -e
cd "$(dirname "$0")/.." || exit 2
sh -n host/boot/lib/sleep.sh

T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

if stat -c %Y / >/dev/null 2>&1; then STATW=; else STATW=1; fi

mkdir -p "$T/bin"
cat > "$T/bin/lipc-get-prop" <<'EOF'
#!/bin/sh
case "$2" in
    isScreenSaver) cat "$TT/is_ss" 2>/dev/null || exit 1 ;;
    flIntensity)   cat "$TT/fl" 2>/dev/null || exit 1 ;;
    screenSaverTimeout) echo 60 ;;
esac
EOF
cat > "$T/bin/lipc-set-prop" <<'EOF'
#!/bin/sh
echo "$*" >> "$TT/lipc.set"
EOF
chmod +x "$T/bin/lipc-get-prop" "$T/bin/lipc-set-prop"

run() {
    rm -rf "$T/w" "$T/x" "$T/lipc.set" "$T/is_ss" "$T/fl"
    mkdir -p "$T/w" "$T/x"
    TT="$T" PATH="$T/bin:$PATH" W="$T/w" X="$T/x" STATW="$STATW" sh -c '
        [ -n "$STATW" ] && stat() { shift 2; /usr/bin/stat -f %m "$1"; }
        t() { :; }; sleep_plog() { :; }; vd_timeout() { shift; "$@"; }
        bat_charging() { return 0; }
        alive() { [ -f "$1" ] && [ "$(cat "$1" 2>/dev/null)" = "ALIVE" ]; }
        pidof() { return 1; }
        . host/boot/lib/sleep.sh
        '"$*"
}

# 1. input.pid not alive -> never triggers powerButton
got=$(run 'touch $W/wake.t; perl -e "utime time-900,time-900,\$ARGV[0]" $W/wake.t; sleep_charge_idle_tick; [ -s "$TT/lipc.set" ] && echo FIRED || echo SKIP')
[ "$got" = SKIP ] || { echo "FAIL: case 1 got $got"; exit 1; }

# 2. input.pid alive, a recent large frame (epd.big fresh, touched by turnlat_tick) -> does NOT trigger powerButton
got=$(run 'echo ALIVE > $W/input.pid; touch $W/wake.t $W/epd.big; perl -e "utime time-900,time-900,\$ARGV[0]" $W/wake.t; sleep_charge_idle_tick; [ -s "$TT/lipc.set" ] && echo FIRED || echo SKIP')
[ "$got" = SKIP ] || { echo "FAIL: case 2 got $got"; exit 1; }
# 2b. only epd.log is fresh (the corner clock redraws a small area every minute) -> that is not activity, triggers
#     (走查 12-25：以前停在一页上充电，时钟每分钟刷新 epd.log，永远进不了屏保)
got=$(run 'echo ALIVE > $W/input.pid; touch $W/wake.t $W/epd.log; perl -e "utime time-900,time-900,\$ARGV[0]" $W/wake.t; sleep_charge_idle_tick; grep -q powerButton "$TT/lipc.set" && echo FIRED || echo SKIP')
[ "$got" = FIRED ] || { echo "FAIL: case 2b got $got"; exit 1; }
# 2c. TURNLAT=0 (no large-frame marker): epd.log itself counts as before
got=$(run 'TURNLAT=0; echo ALIVE > $W/input.pid; touch $W/wake.t $W/epd.log; perl -e "utime time-900,time-900,\$ARGV[0]" $W/wake.t; sleep_charge_idle_tick; [ -s "$TT/lipc.set" ] && echo FIRED || echo SKIP')
[ "$got" = SKIP ] || { echo "FAIL: case 2c got $got"; exit 1; }
# 2d. about to fire, but the statistics had not looked at the last minute yet: turnlat_tick is run first and finds a large frame
got=$(run 'turnlat_tick() { touch $W/epd.big; }; echo ALIVE > $W/input.pid; touch $W/wake.t; perl -e "utime time-900,time-900,\$ARGV[0]" $W/wake.t; sleep_charge_idle_tick; [ -s "$TT/lipc.set" ] && echo FIRED || echo SKIP')
[ "$got" = SKIP ] || { echo "FAIL: case 2d got $got"; exit 1; }

# 3. input.pid alive, all timestamps old -> triggers powerButton
got=$(run 'echo ALIVE > $W/input.pid; touch $W/wake.t $W/epd.log; perl -e "utime time-900,time-900,\$ARGV[0],\$ARGV[1]" $W/wake.t $W/epd.log; sleep_charge_idle_tick; grep -q powerButton "$TT/lipc.set" && echo FIRED || echo SKIP')
[ "$got" = FIRED ] || { echo "FAIL: case 3 got $got"; exit 1; }

# 4. No isScreenSaver, sleep.cur=saver, flIntensity=8 -> breaks deadlock (active)
got=$(run 'echo saver > $W/sleep.cur; echo 8 > $TT/fl; sleep_charging_state')
[ "$got" = active ] || { echo "FAIL: case 4 got $got"; exit 1; }

# 5. No isScreenSaver, sleep.cur=saver, flIntensity=0, lasttouch > saver.t0 -> active
got=$(run 'echo saver > $W/sleep.cur; echo 0 > $TT/fl; echo $(( $(date +%s) - 60 )) > $W/saver.t0; touch $X/lasttouch; sleep_charging_state')
[ "$got" = active ] || { echo "FAIL: case 5 got $got"; exit 1; }

# 6. No isScreenSaver, sleep.cur=saver, flIntensity=0, lasttouch <= saver.t0 -> saver
got=$(run 'echo saver > $W/sleep.cur; echo 0 > $TT/fl; echo $(( $(date +%s) + 10 )) > $W/saver.t0; touch $X/lasttouch; sleep_charging_state')
[ "$got" = saver ] || { echo "FAIL: case 6 got $got"; exit 1; }

# 7. No isScreenSaver, sleep.cur=saver, explicit active arg -> active
got=$(run 'echo saver > $W/sleep.cur; echo 0 > $TT/fl; sleep_charging_state active')
[ "$got" = active ] || { echo "FAIL: case 7 got $got"; exit 1; }

echo "PASS sleep_charge_wake (mini)"
