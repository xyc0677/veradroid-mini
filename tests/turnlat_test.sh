#!/bin/sh
# 翻页延迟统计（watchdog.sh turnlat_tick / turnlat_report）：从 epd.log 的 “in=毫秒” 累计各档次数，慢的记下当时的内存和换入增量；
# 同一帧不重复算；没有新的帧不起 awk；最多留 60 条慢操作；诊断包里有 turn-latency.txt。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
Wd=host/boot/lib/watchdog.sh
{ sed -n '/^turnlat_tick() {/,/^}/p' $Wd; sed -n '/^turnlat_report() {/,/^}/p' $Wd; } > $T/tl.sh
grep -q '^turnlat_tick() {' $T/tl.sh && grep -q '^turnlat_report() {' $T/tl.sh || { echo "FAIL cannot extract turnlat functions"; exit 1; }
cat > $T/env.sh <<'EOF'
W=$T/w; X=$T/x; mkdir -p $W $X
TL_EPDLOG=$W/epd.log; TL_UPTIME=$T/up; TL_VMSTAT=$T/vmstat; TL_MEMINFO=$T/meminfo; SINGLE_APP=com.tencent.weread.eink
: > $T/awk.calls
awk() { echo x >> $T/awk.calls; command awk "$@"; }
up() { echo "$1.00 1" > $T/up; }
vm() { printf 'pgpgin 1\npswpin %s\npswpout 9\npgmajfault %s\n' "$1" "$2" > $T/vmstat; }
mem() { printf 'MemTotal: 500000 kB\nMemFree: 20000 kB\nMemAvailable: %s kB\nCached: 90000 kB\n' "$1" > $T/meminfo; }
fr() { echo "[$1] epd: 1072x1400+0+0 mode=0 wfm=5 full=0 flash=0 anim=0 -> 0 (1 ms) in=$2" >> $W/epd.log; }   # 时间戳(毫秒) 延迟
small() { echo "[$1] epd: 112x132+864+1070 mode=0 wfm=1 full=0 flash=0 anim=0 -> 0 (0 ms)" >> $W/epd.log; }
. $T/tl.sh
EOF
run() { rm -rf $T/w $T/x; T=$T sh -c ". $T/env.sh; $1" 2>&1; }

# 1 分档、停顿后的操作、慢操作那一行
o=$(run 'up 1000; vm 100 200; mem 61440
  fr 10000 120; fr 12000 450; small 12500; fr 14000 900; fr 16000 1200; fr 18000 2500; fr 200000 5000
  turnlat_tick; cat $W/turnlat.st; echo ---; cat $W/turnlat.slow; echo "awk=$(wc -l < $T/awk.calls | tr -d " ")"')
case "$o" in "200000 6 1 1 1 1 1 1 1 1 100 200"*) ;; *) F "first pass state line: [$o]" ;; esac
echo "$o" | grep -q ' in=2500 first=2500 gap=2s avail=60M swpin+=0 majf+=0 fg=com.tencent.weread.eink$' || F "slow line for 2500 ms: [$o]"
echo "$o" | grep -q ' in=5000 first=5000 gap=182s avail=60M ' || F "slow line for 5000 ms after 182 s idle: [$o]"
echo "$o" | grep -q ' in=1200 ' && F "1200 ms is under the 1500 ms slow threshold"
echo "$o" | grep -q '^awk=1$' || F "one awk per pass: [$o]"

# 2 一分钟内不重复跑；到时间但没有新的帧不起 awk；有新的帧只算新的，换入增量按两轮之差
o=$(run 'up 1000; vm 100 200; mem 61440; fr 10000 120; fr 12000 3000; turnlat_tick
  up 1030; fr 13000 100; turnlat_tick; a=$(wc -l < $T/awk.calls | tr -d " ")
  up 1100; touch -t 202001010000 $W/epd.log; turnlat_tick; b=$(wc -l < $T/awk.calls | tr -d " ")
  sleep 1; up 1200; fr 80000 4000; vm 5100 900; mem 30720; turnlat_tick; c=$(wc -l < $T/awk.calls | tr -d " ")
  echo "a=$a b=$b c=$c"; cat $W/turnlat.st; cat $W/turnlat.slow')
echo "$o" | grep -q '^a=1 b=1 c=2$' || F "throttle / no-new-frames skip: [$o]"
echo "$o" | grep -q '^80000 4 2 0 0 0 1 1 1 1 5100 900 ' || F "second pass must only count new frames: [$o]"
echo "$o" | grep -q ' in=4000 first=4000 gap=67s avail=30M swpin+=5000 majf+=700 ' || F "swap-in delta on the slow line: [$o]"
[ "$(echo "$o" | grep -c ' in=3000 ')" = 1 ] || F "old slow line lost or duplicated: [$o]"

# 3 慢操作最多留 60 条；没有 MemAvailable 的老内核用 MemFree + Cached；TURNLAT=0 关掉
o=$(run 'up 1000; vm 1 1; printf "MemFree: 20480 kB\nCached: 40960 kB\n" > $T/meminfo
  i=0; while [ $i -lt 70 ]; do fr $((10000 + i * 1000)) 2000; i=$((i + 1)); done; turnlat_tick
  echo "lines=$(wc -l < $W/turnlat.slow | tr -d " ")"; tail -n 1 $W/turnlat.slow')
echo "$o" | grep -q '^lines=60$' || F "slow list must be capped at 60: [$o]"
echo "$o" | grep -q ' avail=60M ' || F "old kernels: avail = MemFree + Cached: [$o]"
o=$(run 'TURNLAT=0; up 1000; vm 1 1; mem 1; fr 10000 2000; turnlat_tick; ls $W | tr "\n" " "')
case "$o" in *turnlat*) F "TURNLAT=0 must do nothing: [$o]" ;; esac

# 4 报告
o=$(run 'up 1000; vm 100 200; mem 61440; fr 10000 120; fr 12000 2500; turnlat_tick; turnlat_report')
echo "$o" | grep -q '共 2 次' && echo "$o" | grep -q '<300: 1 .*2000-4000: 1 ' && echo "$o" | grep -q ' in=2500 ' || F "report: [$o]"
o=$(run 'turnlat_report'); [ -z "$o" ] || F "report with no data must print nothing: [$o]"

# 4b 大面积帧的记号 $W/epd.big：有新的大面积帧（不管带不带 in=）才碰；只有小更新（角落时钟）不碰
o=$(run 'up 1000; vm 1 1; mem 1; fr 10000 100; turnlat_tick; [ -f $W/epd.big ] && echo big1
  rm -f $W/epd.big; up 1100; sleep 1; small 20000; small 21000; turnlat_tick; [ -f $W/epd.big ] && echo big2 || echo nobig2
  up 1200; sleep 1; echo "[30000] epd: 1072x1400+0+0 mode=0 wfm=5 full=0 flash=0 anim=0 -> 0 (1 ms)" >> $W/epd.log; turnlat_tick; [ -f $W/epd.big ] && echo big3
  cat $W/turnlat.st')
echo "$o" | grep -q '^big1$' || F "first large frame must touch epd.big: [$o]"
echo "$o" | grep -q '^nobig2$' || F "small updates (corner clock) must not touch epd.big: [$o]"
echo "$o" | grep -q '^big3$' || F "a large frame without input must touch epd.big: [$o]"
echo "$o" | grep -q '^30000 1 1 0 0 0 0 0 0 0 1 1 1500800 2 10000 9900 0$' || F "state after small / large frames: [$o]"
# 旧格式（12 个数）的状态行接着用
o=$(run 'up 1000; vm 1 1; mem 1; echo "5000 3 1 1 1 0 0 0 0 0 1 1" > $W/turnlat.st; touch -t 202001010000 $W/turnlat.st; fr 9000 100; turnlat_tick; cat $W/turnlat.st')
echo "$o" | grep -q '^9000 4 2 1 1 0 0 0 0 0 1 1 1500800 1 9000 8900 0$' || F "12-field state line must carry over: [$o]"

# 4c 开机超过 24.8 天：时间戳（毫秒）超过 2147483647，busybox awk 的 %d 写不下，以前 last 停在 2147483647、之后每轮都整份重加
o=$(run 'up 1000; vm 1 1; mem 1; fr 2200000000 100; fr 2200002000 120; turnlat_tick; cat $W/turnlat.st
  up 1100; sleep 1; small 2200003000; turnlat_tick; cat $W/turnlat.st
  up 1200; sleep 1; fr 5000000000 130; turnlat_tick; cat $W/turnlat.st')
echo "$o" | sed -n 1p | grep -q '^2200002000 2 2 ' || F "large timestamps: first pass: [$o]"
echo "$o" | sed -n 2p | grep -q '^2200003000 2 2 ' || F "large timestamps: frames counted again on the second pass: [$o]"
echo "$o" | sed -n 3p | grep -q '^5000000000 3 3 ' || F "large timestamps: third pass: [$o]"

# 4d 同一次触摸后面的补刷不重复算（走查：kv 上点 6 下记成 11 次）：触摸时刻 = 时间戳 - in，相差不到 30 毫秒算同一次；跨两轮也认得
o=$(run 'up 1000; vm 1 1; mem 1; fr 10120 120; fr 10420 420; fr 10900 905; fr 20100 100; turnlat_tick; cat $W/turnlat.st
  up 1100; sleep 1; fr 20500 500; fr 30200 200; turnlat_tick; cat $W/turnlat.st')
echo "$o" | sed -n 1p | grep -q '^20100 2 2 0 0 0 0 0 ' || F "repaints after one touch must count once: [$o]"
echo "$o" | sed -n 2p | grep -q '^30200 3 3 0 0 0 0 0 ' || F "a repaint in the next pass must still be recognised as the same touch: [$o]"

# 4e 屏幕最先有反应的时间（first=）：触摸以后最先出来的一帧多小都算；显示桥自己补发的帧（碰撞补发 / 关窗补刷 / 暗块闪刷的
#    下一帧、mode=5/6/7）不算应用的反应，带 in= 也不算一次操作；触摸之前的小帧不算；上一轮算过的小帧这一轮还认得
o=$(run 'up 1000; vm 1 1; mem 61440
  small 100200; fr 105500 5500
  fr 203000 3000
  echo "[300100] epd: collision fix: 120x72+936+1359 (0% of the screen), 605 ms after the collision (wfm=6 then, over 1-bit), resent GC16 once" >> $W/epd.log
  echo "[300100] epd: 120x72+936+1359 mode=1 wfm=2 full=1 flash=1 anim=0 -> 0 (0 ms) FLASH" >> $W/epd.log
  fr 302000 2000
  echo "[400100] epd: 256x92+408+96 mode=5 wfm=5 full=1 flash=0 anim=0 -> 0 (1 ms)" >> $W/epd.log
  small 399000; fr 402000 2000
  echo "[450000] epd: close fix: back to the screen 1 before (1321 of 1321 changed rows with content match it), 614 ms after the last large refresh, panel matched: partial REAGL once" >> $W/epd.log
  echo "[450002] epd: 1072x1448+0+0 mode=7 wfm=6 full=0 flash=0 anim=0 -> 0 (3 ms) in=1700" >> $W/epd.log
  echo "[460000] epd: collision fix: 1032x1433+32+15 (95% of the screen), 1784 ms after the collision (wfm=1 then, over 1-bit), resent GC16 once" >> $W/epd.log
  echo "[460005] epd: 1032x1433+32+15 mode=1 wfm=2 full=1 flash=1 anim=0 -> 0 (3 ms) FLASH in=1900" >> $W/epd.log
  small 500200; turnlat_tick; cat $W/turnlat.st; echo ---
  up 1100; sleep 1; fr 504000 4000; turnlat_tick; cat $W/turnlat.st; echo ---; cat $W/turnlat.slow; echo ---; turnlat_report')
echo "$o" | sed -n 1p | grep -q '^500200 4 0 0 0 0 3 1 .* 3$' || F "first=: 4 operations, 3 with no reaction within 1 s: [$o]"
echo "$o" | grep -q ' in=5500 first=200 gap=' || F "first=: a small frame 200 ms after the touch is the first reaction: [$o]"
echo "$o" | grep -q ' in=3000 first=3000 gap=' || F "first=: no earlier frame: first = in: [$o]"
[ "$(echo "$o" | grep -c ' in=2000 first=2000 gap=')" = 4 ] || F "first=: the bridge's own repaints (collision fix, mode=5) and frames before the touch are not a reaction: [$o]"
echo "$o" | grep -q ' in=1700 \| in=1900 ' && F "the bridge's own repaints must not count as operations even with in=: [$o]"
echo "$o" | grep -q ' in=4000 first=200 gap=' || F "first=: a small frame counted in the previous pass must still be seen: [$o]"
echo "$o" | grep -q '^504000 5 0 0 0 0 3 2 .* 3$' || F "first=: second pass state: [$o]"
echo "$o" | grep -q '屏幕完全没反应: 3 次' || F "report must print the no-reaction count: [$o]"
# 旧格式（16 个数）的状态行接着用，没反应次数从 0 起
o=$(run 'up 1000; vm 1 1; mem 1; echo "5000 3 1 1 1 0 0 0 0 0 1 1 1500800 3 5000 4900" > $W/turnlat.st; touch -t 202001010000 $W/turnlat.st; fr 9000 1200; turnlat_tick; cat $W/turnlat.st')
echo "$o" | grep -q '^9000 4 1 1 1 1 0 0 0 0 1 1 1500800 4 9000 7800 1$' || F "16-field state line must carry over: [$o]"

# 5 接线
grep -q '_ic_scr="\$W/epd.big"; \[ "\${TURNLAT:-1}" = 1 \] || _ic_scr="\$W/epd.log"' host/boot/lib/sleep.sh || F "charging-idle check must look at epd.big (epd.log only when TURNLAT=0)"
sed -n '/^sleep_charge_idle_tick() {/,/^}/p' host/boot/lib/sleep.sh | grep -q 'for _icf in "\$W/lastinput" "\$X/lasttouch" "\$_ic_scr" "\$W/wake.t" "\$W/booted"' || F "charging-idle activity list"
grep -q 'type turnlat_tick >/dev/null 2>&1 && turnlat_tick' $Wd || F "watchdog loop does not call turnlat_tick"
grep -q 'turnlat_report > "\$_md_stage/turn-latency.txt"' host/boot/lib/mini-diag.sh || F "diagnostics do not include turn-latency.txt"
sed -n '/^bat_poke_tick() {/,/^}/p' $Wd | grep -q '\$(cut ' && F "bat_poke_tick still forks cut"
[ $fail = 0 ] && echo "=== turnlat_test: PASS ===" || { echo "=== turnlat_test: FAIL ==="; exit 1; }
