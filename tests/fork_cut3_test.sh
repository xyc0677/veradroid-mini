#!/bin/sh
# 看门狗少起进程，第四批（0.4.125）：
#  1 readstat.sh rd_clock：一轮要的开机秒数 / 墙上时间 / 最近摸屏时间一次 stat 取齐（以前 cut + date + 两次 stat，一轮 6 个进程）
#  2 watchdog.sh single_app_autowifi_tick：确认省电开着以后隔 SAW_PS_EVERY（5）轮再问；有 $W/wifi.ps（别处关过）时照旧每轮问
#  3 afterboot.sh is_charging_now：内建读；电源节点明确说 Discharging 时不问 lipc；说不清的机型照旧问
#  4 weread_profile_aot_tick：先看是否在充电，再查应用是否已装
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
L=host/boot/lib

# ---- 1 rd_clock ----
mkdir -p $T/w $T/x
cat > $T/rc.sh <<'EOF'
. "$REPO/host/boot/lib/readstat.sh"
: > $T/calls
date() { echo date >> $T/calls; command date "$@"; }
cut() { echo cut >> $T/calls; command cut "$@"; }
# 假 stat：照 busybox “stat -c '%n %Y' 文件…” 的输出，时间取 <文件>.mt；文件不存在就不出那一行（真的会报错到 stderr）
stat() { echo stat >> $T/calls; shift 2; for _f in "$@"; do [ -e "$_f" ] && echo "$_f $(cat "$_f.mt")"; done; return 0; }
echo 1800000500 > $W/rd.now.mt
case $CASE in
    both) : > $X/lasttouch; echo 1800000100 > $X/lasttouch.mt; : > $W/lastinput; echo 1800000300 > $W/lastinput.mt ;;
    touch) : > $X/lasttouch; echo 1800000200 > $X/lasttouch.mt ;;
    none) ;;
esac
rd_clock
echo "wall=$RD_WALL touch=$RD_TOUCH up=$RD_UP calls=$(tr '\n' ' ' < $T/calls)"
EOF
rc() { rm -rf $T/w $T/x; mkdir -p $T/w $T/x; REPO=$PWD T=$T W=$T/w X=$T/x CASE=$1 sh $T/rc.sh 2>&1; }
o=$(rc both); case "$o" in "wall=1800000500 touch=1800000300 up="*"calls=stat ") ;; *) F "rd_clock both files: [$o]" ;; esac
o=$(rc touch); case "$o" in "wall=1800000500 touch=1800000200 up="*"calls=stat ") ;; *) F "rd_clock only lasttouch: [$o]" ;; esac
o=$(rc none); case "$o" in "wall=1800000500 touch=0 up="*"calls=stat ") ;; *) F "rd_clock no touch files: [$o]" ;; esac
[ -f $T/w/rd.now ] || F "rd_clock did not create \$W/rd.now"
# stat 不认 -c（没有输出）：退回 rd_wall / rd_mtime，不能留空
cat > $T/rc2.sh <<'EOF'
. "$REPO/host/boot/lib/readstat.sh"
stat() { return 1; }
rd_wall() { echo 1800000900; }
rd_mtime() { case "$1" in */lasttouch) echo 1800000700 ;; *) echo 1800000800 ;; esac; }
rd_clock; echo "wall=$RD_WALL touch=$RD_TOUCH"
EOF
o=$(REPO=$PWD W=$T/w X=$T/x sh $T/rc2.sh 2>&1); [ "$o" = "wall=1800000900 touch=1800000800" ] || F "rd_clock fallback: [$o]"
# 真的 stat 认 -c 的机器上（Linux / busybox）：墙上时间和 date 差不超过 3 秒，摸屏时间 = 文件的真实修改时间
if stat -c %Y / >/dev/null 2>&1; then
    cat > $T/rc3.sh <<'EOF'
. "$REPO/host/boot/lib/readstat.sh"
: > $X/lasttouch; touch -d '2020-01-01 00:00:00' $X/lasttouch 2>/dev/null || touch -t 202001010000 $X/lasttouch
: > $W/lastinput
rd_clock; n=$(date +%s); d=$((n - RD_WALL)); [ $d -ge -3 ] && [ $d -le 3 ] && e=$((n - RD_TOUCH)) && [ $e -ge -3 ] && [ $e -le 3 ] && echo ok || echo "bad wall=$RD_WALL touch=$RD_TOUCH now=$n"
EOF
    rm -rf $T/w $T/x; mkdir -p $T/w $T/x
    o=$(REPO=$PWD W=$T/w X=$T/x sh $T/rc3.sh 2>&1); [ "$o" = ok ] || F "rd_clock with the real stat: [$o]"
else
    echo "fork_cut3: this stat has no -c, real-stat part skipped (runs on the build host)"
fi
grep -q 'rd_clock; rt_now=\$RD_UP; rt_wall=\$RD_WALL' $L/readstat.sh || F "rd_tick does not use rd_clock"
sed -n '/^rd_tick() {/,/^}/p; /^rd_reading() {/,/^}/p' $L/readstat.sh | grep -q '\$(cat \|\$(rd_up)\|\$(rd_wall)\|\$(rd_mtime' && F "rd_tick / rd_reading still fork for the clock or rd.cur"

# ---- 2 single_app_autowifi_tick ----
sed -n '/^single_app_autowifi_tick() {/,/^}/p' $L/watchdog.sh > $T/saw.sh
cat > $T/aw.sh <<'EOF'
. $T/saw.sh
single_app_active() { return 0; }; wifi_ps_active() { return 1; }; t() { :; }
SINGLE_APP_AUTOWIFI=1; NET_SYS=$T/net; NET_UPTIME=$T/up
mkdir -p $NET_SYS/wlan0/statistics; echo 1000 > $NET_SYS/wlan0/statistics/rx_bytes; echo 1000 > $NET_SYS/wlan0/statistics/tx_bytes
: > $T/q; echo "$START" > $T/st
wifi_ps_state() { echo q >> $T/q; cat $T/st; }
iw() { echo on > $T/st; }
u=5000; i=0
while [ $i -lt $ROUNDS ]; do
    u=$((u + 20)); echo "$u.00 1" > $NET_UPTIME
    [ "$MARK" = 1 ] && : > $W/wifi.ps
    [ "$i" = "${OFF_AT:-x}" ] && echo off > $T/st
    single_app_autowifi_tick
    i=$((i + 1))
done
echo "asked=$(wc -l < $T/q | tr -d ' ') state=$(cat $T/st)"
EOF
aw() { rm -rf $T/w $T/net; mkdir -p $T/w; T=$T W=$T/w START=$1 ROUNDS=$2 MARK=${3:-0} OFF_AT=${4:-x} sh $T/aw.sh 2>&1; }
# 第 1 轮只记流量；第 2 轮问一次（on）→ 后面 5 轮不问 → 第 8 轮再问
o=$(aw on 7); [ "$o" = "asked=1 state=on" ] || F "autowifi: power save already on, 7 rounds: [$o] (want asked=1)"
o=$(aw on 8); [ "$o" = "asked=2 state=on" ] || F "autowifi: 8 rounds: [$o] (want asked=2)"
o=$(aw off 3); [ "$o" = "asked=1 state=on" ] || F "autowifi: off -> must be turned on at the first check: [$o]"
# 别处关过（有 wifi.ps）：每轮都问
o=$(aw on 6 1); [ "$o" = "asked=5 state=on" ] || F "autowifi: with \$W/wifi.ps it must ask every round: [$o] (want asked=5)"
# Kindle 自己把省电关了（没有 wifi.ps）：最多晚 5 轮开回去
o=$(aw on 9 0 3); case "$o" in *"state=on") ;; *) F "autowifi: power save turned off behind our back not restored within 5 rounds: [$o]" ;; esac
grep -q '_saw_d=\$(' $T/saw.sh && F "autowifi: wifi device still found in a subshell"

# ---- 3 is_charging_now ----
sed -n '/^is_charging_now() {/,/^}/p' $L/afterboot.sh > $T/ic.sh
mkdir -p $T/bin; printf '#!/bin/sh\necho lipc >> %s/lipc.calls\necho "${LIPC_SAYS:-0}"\n' "$T" > $T/bin/lipc-get-prop; chmod +x $T/bin/lipc-get-prop
ic() { # 节点内容（空格分开，- = 没有节点） lipc 的回答 -> “返回值 lipc 被问了几次”
    rm -rf $T/ps $T/lipc.calls; mkdir -p $T/ps; n=0
    for v in $1; do [ "$v" = - ] && continue; n=$((n + 1)); mkdir -p $T/ps/s$n; echo "$v" | tr _ ' ' > $T/ps/s$n/status; done
    ( PATH=$T/bin:$PATH; IC_SUPPLY=$T/ps; LIPC_SAYS=$2; export LIPC_SAYS; . $T/ic.sh; is_charging_now; echo "$? $( { wc -l < $T/lipc.calls; } 2>/dev/null | tr -d ' ')" )
}
[ "$(ic Discharging 1)" = "1 " ] || F "is_charging_now: Discharging must be 'no' without asking lipc: [$(ic Discharging 1)]"
[ "$(ic Charging 0)" = "0 " ] || F "is_charging_now: Charging: [$(ic Charging 0)]"
[ "$(ic Full 0)" = "0 " ] || F "is_charging_now: Full: [$(ic Full 0)]"
[ "$(ic 'Discharging Charging' 0)" = "0 " ] || F "is_charging_now: one node charging wins: [$(ic 'Discharging Charging' 0)]"
[ "$(ic Unknown 1)" = "0 1" ] || F "is_charging_now: Unknown must still ask lipc: [$(ic Unknown 1)]"
[ "$(ic Not_charging 1)" = "0 1" ] || F "is_charging_now: 'Not charging' must still ask lipc: [$(ic Not_charging 1)]"
[ "$(ic - 1)" = "0 1" ] || F "is_charging_now: no nodes -> lipc: [$(ic - 1)]"
[ "$(ic - 0)" = "1 1" ] || F "is_charging_now: no nodes, lipc says no: [$(ic - 0)]"
grep -q '\$(cat ' $T/ic.sh && F "is_charging_now still forks cat"

# ---- 4 充电检查在前 ----
sed -n '/^weread_profile_aot_tick() {/,/^}/p' $L/afterboot.sh > $T/wa.sh
a=$(grep -n 'is_charging_now || return 0' $T/wa.sh | head -n 1 | cut -d: -f1); b=$(grep -n 'pkg_installed "\$_wa_pkg"' $T/wa.sh | head -n 1 | cut -d: -f1)
[ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] || F "weread_profile_aot_tick: the charging check must come before pkg_installed"
grep -q '^ab_stopping() { ab_sp=; \[ -r /tmp/veradroid-mini-stop.pid \]' $L/afterboot.sh || F "ab_stopping still forks cat"

[ $fail = 0 ] && echo "=== fork_cut3_test: PASS ===" || { echo "=== fork_cut3_test: FAIL ==="; exit 1; }
