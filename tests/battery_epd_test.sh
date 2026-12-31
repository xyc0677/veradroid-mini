#!/bin/sh
# #409（Mini PW6 5.20.2：Mini 显示的电量和 Kindle 不一致）和显示桥更新（完整版 display/epd.c 12-17 的修复）的离线测试：
#  1. status_bat_refresh：状态文件的 battery= / charging= 跟着 powerd 改；值没变不重写；文件不在不建；坏值不写
#  2. batmirror_update：按 powerd 改写电量镜像文件（capacity / status / 充电口 online），powerd 读不到不改
#  3. bat_poke_tick（看门狗）：问 powerd、改镜像和状态文件、照旧发 change uevent；KS3 / KSC 不问 powerd；3 分钟一轮
#  4. 接线：容器挂 sysfs 之后建电量镜像；拉面板时 status_bat_poke 先同步镜像；诊断里有 #408 / #409 要看的东西
#  5. host/bin/veradroid-epd 是完整版 9af54fdd 之后的 display/epd.c 编的（i.MX 等待线程 8c2fc688 的字符串在），
#     带撕裂帧重读补刷（#422 #423，TORNFIX）、安静后对账补刷（#438 #439，RECONCILE）、碰撞补发（#422 S20，COLLFIX）
#     和双指刷新现场记录 / 回到前一屏补刷（#446 #451 #452 S23，FULL T / CLOSEFIX）
# 用法：sh tests/battery_epd_test.sh   全过返回 0
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); echo "  [PASS] $1"; }
bad()  { FAIL=$((FAIL + 1)); echo "  [FAIL] $1" >&2; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# 在子 shell 里载入 status.sh + watchdog.sh，lipc / vd_timeout / t 都换成桩：powerd 的值从 $T/h/powerd 读
host_run() {
    rm -rf $T/h; mkdir -p $T/h/w $T/h/x/ctl $T/h/sys $T/h/psy $T/h/bin
    cat > $T/h/bin/lipc-get-prop <<'EOF'
#!/bin/sh
echo "$2" >> "$HT/lipc.calls"
case "$2" in
    battLevel) cat "$HT/powerd.level" 2>/dev/null ;;
    isCharging) cat "$HT/powerd.chg" 2>/dev/null ;;
esac
EOF
    chmod 755 $T/h/bin/lipc-get-prop
    HT=$T/h W=$T/h/w X=$T/h/x SYS=$T/h/sys BAT_PS_DIR=$T/h/psy BAT_UPTIME=$T/h/uptime REPO_DIR=$REPO_DIR PATH="$T/h/bin:$PATH" sh -c '
        t() { echo "$*" >> $W/log; }
        vd_timeout() { shift; "$@"; }
        . "$REPO_DIR/host/boot/lib/status.sh"
        . "$REPO_DIR/host/boot/lib/watchdog.sh"
        mkbat() { mkdir -p $BAT_PS_DIR/$1; echo Battery > $BAT_PS_DIR/$1/type; echo $2 > $BAT_PS_DIR/$1/capacity; echo Discharging > $BAT_PS_DIR/$1/status; : > $BAT_PS_DIR/$1/uevent; }
        '"$1"'
    '
}
STATUS='battery=80
charging=0
light=12
invert=0'

echo "--- status_bat_refresh ---"
out=$(host_run "printf '%s\n' '$STATUS' > \$X/ctl/status; status_bat_refresh 71 0; cat \$X/ctl/status")
[ "$out" = "battery=71
charging=0
light=12
invert=0" ] && ok "battery= follows powerd, other lines kept" || bad "refresh: [$out]"
out=$(host_run "printf '%s\n' '$STATUS' > \$X/ctl/status; status_bat_refresh 80 1; grep -E '^(battery|charging)=' \$X/ctl/status | tr '\n' ' '")
[ "$out" = "battery=80 charging=1 " ] && ok "charging= follows powerd isCharging" || bad "charging: [$out]"
out=$(host_run "printf '%s\n' '$STATUS' > \$X/ctl/status; ls -i \$X/ctl/status | cut -d' ' -f1 > \$W/i0; status_bat_refresh 80 0; ls -i \$X/ctl/status | cut -d' ' -f1 > \$W/i1; cmp -s \$W/i0 \$W/i1 && echo SAME")
[ "$out" = SAME ] && ok "unchanged values: status file not rewritten" || bad "rewrote unchanged status: [$out]"
out=$(host_run 'status_bat_refresh 50 0; [ -e $X/ctl/status ] && echo MADE; echo done')
[ "$out" = done ] && ok "no status file: nothing created" || bad "created status: [$out]"
out=$(host_run "printf '%s\n' '$STATUS' > \$X/ctl/status; status_bat_refresh '' 0; status_bat_refresh abc 0; status_bat_refresh 101 0; sed -n 1p \$X/ctl/status")
[ "$out" = "battery=80" ] && ok "empty / non-numeric / >100 from powerd ignored" || bad "bad values: [$out]"

echo "--- batmirror_update ---"
out=$(host_run 'mkdir -p $W/psy/bd71827_bat $W/psy/bd71827_ac; echo 65 > $W/psy/bd71827_bat/capacity; echo Discharging > $W/psy/bd71827_bat/status; echo 0 > $W/psy/bd71827_ac/online
    printf "Battery bd71827_bat capacity\nBattery bd71827_bat status\nUSB_CDP bd71827_ac online\n" > $W/psy/list
    batmirror_update 64 0; echo "$(cat $W/psy/bd71827_bat/capacity) $(cat $W/psy/bd71827_bat/status) $(cat $W/psy/bd71827_ac/online)"
    batmirror_update 64 1; echo "$(cat $W/psy/bd71827_bat/capacity) $(cat $W/psy/bd71827_bat/status) $(cat $W/psy/bd71827_ac/online)"
    batmirror_update 100 1; echo "$(cat $W/psy/bd71827_bat/capacity) $(cat $W/psy/bd71827_bat/status)"
    batmirror_update "" ""; echo "$(cat $W/psy/bd71827_bat/capacity)"')
[ "$out" = "64 Discharging 0
64 Charging 1
100 Full
100" ] && ok "mirror files follow powerd (65 raw -> 64 Kindle), charging -> online 1, powerd missing -> unchanged" || bad "mirror: [$out]"
out=$(host_run 'mkdir -p $W/psy/b; echo 70 > $W/psy/b/capacity; printf "Battery b capacity\n" > $W/psy/list; ls -i $W/psy/b/capacity | cut -d" " -f1 > $W/i0; batmirror_update 69 0; ls -i $W/psy/b/capacity | cut -d" " -f1 > $W/i1; cmp -s $W/i0 $W/i1 && echo "SAMEINODE $(cat $W/psy/b/capacity)"')
[ "$out" = "SAMEINODE 69" ] && ok "mirror file rewritten in place (bind mount keeps the inode)" || bad "inode: [$out]"
out=$(host_run 'batmirror_update 50 0; echo ok')
[ "$out" = ok ] && ok "no mirror (setup skipped): update is a no-op" || bad "no-list: [$out]"

echo "--- bat_poke_tick ---"
out=$(host_run "echo 64 > \$HT/powerd.level; echo 0 > \$HT/powerd.chg; echo pw6 > \$SYS/model; echo '1000.5 0' > \$BAT_UPTIME
    printf '%s\n' '$STATUS' > \$X/ctl/status; mkbat bd71827_bat 65
    mkdir -p \$W/psy/bd71827_bat; echo 65 > \$W/psy/bd71827_bat/capacity; printf 'Battery bd71827_bat capacity\n' > \$W/psy/list
    bat_poke_tick; echo \"\$(sed -n 1p \$X/ctl/status) \$(cat \$W/psy/bd71827_bat/capacity) \$(cat \$BAT_PS_DIR/bd71827_bat/uevent)\"
    echo 63 > \$HT/powerd.level; echo '1100.0 0' > \$BAT_UPTIME; bat_poke_tick; sed -n 1p \$X/ctl/status
    echo '1200.0 0' > \$BAT_UPTIME; bat_poke_tick; sed -n 1p \$X/ctl/status")
[ "$out" = "battery=64 64 change
battery=64
battery=63" ] && ok "watchdog tick: status + mirror follow powerd, uevent still sent, at most every 180 s" || bad "tick: [$out]"
out=$(host_run "echo 64 > \$HT/powerd.level; echo 0 > \$HT/powerd.chg; echo pw6 > \$SYS/model; echo '1000.0 0' > \$BAT_UPTIME
    printf '%s\n' '$STATUS' > \$X/ctl/status; bat_poke_tick; echo 50 > \$HT/powerd.level; echo '1100.0 0' > \$BAT_UPTIME; bat_poke_tick; sed -n 1p \$X/ctl/status")
[ "$out" = "battery=64" ] && ok "second tick inside 180 s does nothing" || bad "interval: [$out]"
out=$(host_run "echo 64 > \$HT/powerd.level; echo ks3 > \$SYS/model; echo '1000.0 0' > \$BAT_UPTIME; printf '%s\n' '$STATUS' > \$X/ctl/status
    bat_poke_tick; [ -s \$HT/lipc.calls ] && echo LIPC; sed -n 1p \$X/ctl/status")
[ "$out" = "battery=80" ] && ok "KS3 / KSC: no powerd lipc from the watchdog tick" || bad "ks3: [$out]"
out=$(host_run "echo 64 > \$HT/powerd.level; echo 1 > \$HT/powerd.chg; mkdir -p \$W/psy/b; echo 70 > \$W/psy/b/capacity; printf 'Battery b capacity\n' > \$W/psy/list
    status_bat_poke; cat \$W/psy/b/capacity; : > \$W/frozen; echo 10 > \$HT/powerd.level; status_bat_poke; cat \$W/psy/b/capacity")
[ "$out" = "64
64" ] && ok "status_bat_poke (panel pull) syncs the mirror, not while frozen" || bad "poke: [$out]"

echo "--- wiring ---"
CT=$REPO_DIR/host/boot/lib/container.sh
_s=$(grep -n 'mount -t sysfs -o ro sysfs $R/sys' "$CT" | cut -d: -f1); _m=$(grep -n 'batmirror_setup "$R"' "$CT" | cut -d: -f1)
[ -n "$_s" ] && [ -n "$_m" ] && [ "$_m" -gt "$_s" ] && ok "container.sh sets up the battery mirror after mounting sysfs" || bad "container.sh: batmirror_setup missing or before sysfs ($_s/$_m)"
grep -q 'capacity" -gt 100\|_bcap" -gt 100' "$CT" && ok "container.sh hides fake Battery supplies (capacity > 100 / no status)" || bad "container.sh: fake battery filter missing"
grep -q 'status_bat_refresh "$bp_l" "$bp_cg"' "$REPO_DIR/host/boot/lib/watchdog.sh" && ok "watchdog tick refreshes the status battery" || bad "watchdog: no status_bat_refresh"
MD=$REPO_DIR/host/boot/lib/mini-diag.sh
grep -q 'display overrides (#408)' "$MD" && grep -q 'battery (#409)' "$MD" && ok "mini diag records invert sources (#408) and battery sources (#409)" || bad "mini-diag: #408/#409 sections missing"
grep -q 't "invert: ${cur:-0} -> $n' "$REPO_DIR/host/boot/lib/cmd.sh" && ok "cmd.sh logs every invert toggle (native panel / gesture)" || bad "cmd.sh: invert toggle not logged"
KB=$REPO_DIR/android/MiniStub/src/com/veradroid/mini/KfbBridge.java
grep -q 'hostPct <= 0 && pct > 0' "$KB" && ok "MiniStub prefers the host status battery (kept fresh by the watchdog now)" || bad "KfbBridge battery preference changed: re-check #409"

echo "--- display bridge binary ---"
E=$REPO_DIR/host/bin/veradroid-epd
if [ -f "$E" ]; then
    LC_ALL=C grep -aq 'VD_EPD_IMX_WAITLOCK' "$E" && LC_ALL=C grep -aq 'imx wait est=' "$E" \
        && ok "veradroid-epd built from mainline display/epd.c with 8c2fc688 (i.MX wait thread) and later" || bad "veradroid-epd is older than mainline 8c2fc688"
    LC_ALL=C grep -aq 'FLIPCOUNT' "$E" && LC_ALL=C grep -aq 'NOFLIP' "$E" && LC_ALL=C grep -aq 'ANIMHOLD' "$E" && LC_ALL=C grep -aq 'TEARLOCK' "$E" \
        && ok "veradroid-epd still takes the host commands Mini sends (FLIPCOUNT / NOFLIP / ANIMHOLD / TEARLOCK)" || bad "veradroid-epd lost a host command"
    # #422 #423（KPW4 微信读书“想法”返回后不刷新）：读到撕裂帧约 100 ms 后同一区域重读补刷一次
    LC_ALL=C grep -aq 'TORNFIX' "$E" && LC_ALL=C grep -aq 'torn read: re-read rows' "$E" \
        && ok "veradroid-epd re-reads a torn frame once (#422 #423, TORNFIX)" || bad "veradroid-epd has no torn-read re-read (#422 #423)"
    # #422 #423 #438 #439（S17）：屏幕安静约 0.5 秒后核对一次屏上内容，没刷上的地方补刷（RECONCILE，STATS 里有计数）
    LC_ALL=C grep -aq 'RECONCILE' "$E" && LC_ALL=C grep -aq 'epd: reconcile: %ld px differ' "$E" && LC_ALL=C grep -aq 'reconcile %s checks=' "$E" \
        && ok "veradroid-epd reconciles the panel once the screen is quiet (#438 #439, RECONCILE)" || bad "veradroid-epd has no quiet reconcile (#438 #439)"
    # #422（S20）：i.MX 上大块刷新和还在刷的区域碰撞时，等那块刷完补发一次（COLLFIX，STATS 里有 collfix 行）
    LC_ALL=C grep -aq 'COLLFIX' "$E" && LC_ALL=C grep -aq 'epd: collision fix: %dx%d+%d+%d' "$E" && LC_ALL=C grep -aq 'collfix %s fixes=' "$E" \
        && ok "veradroid-epd resends a collided area once (#422, COLLFIX)" || bad "veradroid-epd has no collision fix (#422 S20)"
    # #422 #446 #451 #452（S23）：双指整屏刷新（action.sh 发 FULL T）时先把之前 3 秒的现场写进日志，STATS 有 twofinger=；
    # 回到前一屏且对账 0 差异时整屏补发一次（CLOSEFIX）
    LC_ALL=C grep -aq 'CLOSEFIX' "$E" && LC_ALL=C grep -aq 'epd: twofinger #%lu' "$E" && LC_ALL=C grep -aq 'twofinger=%lu userfull=%lu' "$E" \
        && LC_ALL=C grep -aq 'epd: close fix: back to the screen' "$E" \
        && ok "veradroid-epd logs what happened before a two-finger refresh and has the close fix (#422 #446 #451 #452, S23)" \
        || bad "veradroid-epd has no two-finger dump / close fix (S23)"
    grep -q 'fifo_put "FULL ${UF:-U}"' "$REPO_DIR/host/boot/action.sh" && grep -q 'clear)  POS=t; UF=T; run_action' "$REPO_DIR/host/boot/action.sh" \
        && ok "action.sh marks the two-finger refresh as FULL T (S23)" || bad "action.sh does not send FULL T for the two-finger tap (S23)"
    [ "$(LC_ALL=C head -c 4 "$E" | od -An -c | tr -d ' ')" = '177ELF' ] && ok "veradroid-epd is an ELF" || bad "veradroid-epd not an ELF"
else
    bad "host/bin/veradroid-epd missing"
fi
# 宿主发给显示桥的命令都还认（appprof / settings / cmd 里的首词）
for _c in ANIM SET COLOR HOLD FLIPCOUNT NEWWIN PACE CLEAN REAGL SETTLE2 SCROLLDU IMG SCROLLDELAY SCROLLSTYLE SCROLLWFM GCN MONO MAXDEFER FLIPINPUT TURNHOLD QPASS FULL; do
    LC_ALL=C grep -aq "$_c" "$E" || bad "veradroid-epd does not know host command $_c"
done
ok "every host command word is present in veradroid-epd"

echo "=== battery_epd_test: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
