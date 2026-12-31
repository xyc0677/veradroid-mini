#!/bin/sh
# 电量记录每行末尾的 top=…：这 10 分钟里谁用了 CPU（energy.sh bat_cpu_who）。用假的 /proc 跑两次，核对差值、排序、取整和进程名处理。
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
AWKBIN=${AWKBIN:-awk}
for E in ${ENERGY_FILES:-host/boot/lib/energy.sh}; do
    h=mini
    T=$(mktemp -d); mkdir -p $T/w $T/proc
    st() { mkdir -p $T/proc/$1; printf '%s (%s) S 1 1 1 0 -1 4194560 100 0 0 0 %s %s 0 0 20 0 1 0 100 1000 100\n' "$1" "$2" "$3" "$4" > $T/proc/$1/stat; }
    # AWKBIN="busybox awk" 时换一个 awk 来跑（在 build host 上核对 BusyBox 的行为）；默认用系统的
    { [ "$AWKBIN" = awk ] || echo "awk() { $AWKBIN \"\$@\"; }"; sed -n '/^bat_cpu_who() {/,/^}/p' $E; } > $T/f.sh
    grep -q '^bat_cpu_who() {' $T/f.sh || { bad "$h: no bat_cpu_who"; continue; }
    run() { W=$T/w VD_PROC=$T/proc sh -c "cut() { echo $1; }; . $T/f.sh; bat_cpu_who"; }
    # 第一次：只记快照，不输出
    st 10 system_server 1000 500; st 11 vdmemd 100 900; st 12 "Binder:10 (x)" 50 50; st 13 idle_thing 5 5; st 14 ksmd 0 2000
    o=$(run 1000); [ -z "$o" ] && [ -s $T/w/bat.who ] && ok "$h: first call only takes a snapshot" || bad "$h: first call printed [$o]"
    # 600 秒后：system_server +4800 tick（8%）、vdmemd +2400（4%）、ksmd +1800（3%）、带空格括号的进程 +600（1%）、idle +30（0.05%，不到 0.5% 不列）；新出现的进程 +900（1.5% → 2）
    st 10 system_server 4000 2300; st 11 vdmemd 300 3100; st 12 "Binder:10 (x)" 350 350; st 13 idle_thing 20 20; st 14 ksmd 0 3800; st 15 newproc 600 300
    o=$(run 1600)
    [ "$o" = " top=system_server:8,vdmemd:4,ksmd:3,newproc:2" ] && ok "$h: deltas, order, rounding, new process, at most 4" || bad "$h: got [$o]"
    # exited=：/proc/stat 的总账比还活着的进程多出来的部分（已经退出的短命进程）。总账：上次 20000，这次 +10530（活着的合计 10530-… 见下）
    printf 'cpu  12000 0 8000 900000 0 0 0\ncpu0 1 1 1 1\nintr 5\n' > $T/proc/stat; run 2000 >/dev/null
    st 10 system_server 4600 2300; printf 'cpu  15000 0 11000 950000 0 0 0\n' > $T/proc/stat     # 600 秒里总账 +6000，活着的只有 system_server +600 → 退出的 5400 tick = 9%
    o=$(run 2600); case "$o" in *" top=system_server:1 exited=9") ok "$h: exited= is the total minus the processes still alive" ;; *) bad "$h: exited got [$o]" ;; esac
    rm -f $T/proc/stat; run 2700 >/dev/null
    # 进程名里的空格和括号
    rm -rf $T/proc/10 $T/proc/11 $T/proc/14 $T/proc/15; st 12 "Binder:10 (x)" 3350 3350
    o=$(run 3300); [ "$o" = " top=Binder:10_(x):10" ] && ok "$h: names with spaces and brackets" || bad "$h: name handling [$o]"
    # 没人用 CPU：不输出 top=
    o=$(run 3900); [ -z "$o" ] && ok "$h: nothing above 0.5%: no column" || bad "$h: idle printed [$o]"
    grep -q '\$(bat_cpu_cols)\$(bat_env_cols)\$(bat_power_cols)\$(bat_cpu_freq)\$(bat_cpu_who)"$' $E && grep -q 'echo "\$_bl_l" >> \$f' $E && ok "$h: appended to each battery.log row" || bad "$h: not wired into bat_log"
    # 用加载器启动的程序：写出真正的程序名
    sed -n '/^bat_ld_name() {/,/^}/p' $E > $T/l.sh; mkdir -p $T/pl/40 $T/pl/41; echo sh > $T/pl/40/comm; echo ld-linux-armhf. > $T/pl/41/comm
    ldn() { VD_PROC=$T/pl sh -c '. "$1"; _bl_l="$2"; bat_ld_name; echo "$_bl_l"' x $T/l.sh "$1"; }
    printf '/mnt/us/x/lib/ld-linux-armhf.so.3\000--library-path\000/mnt/us/x/lib\000/mnt/us/x/python3.11\000-u\000/mnt/us/x/my page.py\000--quiet\000' > $T/pl/41/cmdline
    o=$(ldn '1 50 0 run top=a:9,ld-linux-armhf.:7,b:2 exited=1'); [ "$o" = '1 50 0 run top=a:9,my_page.py:7,b:2 exited=1' ] && ok "$h: loader name replaced by the script" || bad "$h: loader got [$o]"
    printf 'ld.so\000/opt/tool\000arg\000' > $T/pl/41/cmdline; o=$(ldn 'top=ld-linux-armhf.:7'); [ "$o" = 'top=tool:7' ] && ok "$h: plain program" || bad "$h: loader program [$o]"
    : > $T/pl/41/cmdline; o=$(ldn 'top=ld-linux-armhf.:7'); [ "$o" = 'top=ld-linux-armhf.:7' ] && ok "$h: unreadable command line: unchanged" || bad "$h: loader unknown [$o]"
    # fl= / wf=：背光档位和 Wi-Fi 开关（读宿主的状态文件）
    { [ "$AWKBIN" = awk ] || echo "awk() { $AWKBIN \"\$@\"; }"; sed -n '/^bat_env_cols() {/,/^}/p' $E; } > $T/e.sh
    mkdir -p $T/x/ctl; printf 'battery=80\nlight=12\nlightmax=24\nwifi=1\nwificonn=1\n' > $T/x/ctl/status
    o=$(X=$T/x sh -c ". $T/e.sh; bat_env_cols"); [ "$o" = " fl=12 wf=1" ] && ok "$h: fl= / wf= from the status file" || bad "$h: env cols got [$o]"
    o=$(X=$T/nox sh -c ". $T/e.sh; bat_env_cols"); [ -z "$o" ] && ok "$h: no status file: no columns" || bad "$h: env cols without status [$o]"
    # hi=：最高频率上的时间占比（time_in_state 两次快照相减）
    { [ "$AWKBIN" = awk ] || echo "awk() { $AWKBIN \"\$@\"; }"; sed -n '/^bat_cpu_freq() {/,/^}/p' $E; } > $T/g.sh
    printf '396000 1000\n792000 500\n996000 200\n' > $T/tis
    o=$(W=$T/w VD_TIS=$T/tis sh -c ". $T/g.sh; bat_cpu_freq"); [ -z "$o" ] && [ -s $T/w/bat.freq ] && ok "$h: hi= first call only takes a snapshot" || bad "$h: hi first call [$o]"
    printf '396000 1600\n792000 600\n996000 500\n' > $T/tis      # +600 / +100 / +300 → 最高频 30%
    o=$(W=$T/w VD_TIS=$T/tis sh -c ". $T/g.sh; bat_cpu_freq"); [ "$o" = " hi=30" ] && ok "$h: hi= share of time at the top frequency" || bad "$h: hi got [$o]"
    o=$(W=$T/w VD_TIS=$T/none sh -c ". $T/g.sh; bat_cpu_freq"); [ -z "$o" ] && ok "$h: no cpufreq stats: no column" || bad "$h: hi without stats [$o]"
    { echo 'BEGIN { exit }'; sed -n '/^bat_cpu_freq() {/,/^}/p' $E | sed -n "/awk -v prev=/,/}' \"\$_bf\" 2>\/dev\/null/p" | sed "1s/.*awk -v prev=.* '//; \$s/}' \"\$_bf\" 2>\/dev\/null\$/}/"; } > $T/q.awk
    o=$($AWKBIN -f $T/q.awk </dev/null 2>&1); [ -z "$o" ] && ok "$h: hi= parse-only run prints nothing" || bad "$h: hi parse-only run says: $o"
    grep -q 'out = out sep best' $E && ! sed -n '/^bat_cpu_who() {/,/^}/p' $E | grep -q 'out = out (' && ok "$h: no 'x = x (…)' concatenation (old BusyBox awk)" || bad "$h: old-awk unsafe concatenation"
    # 门禁（oldbb_check.sh）在老 BusyBox 上这样试跑每段 awk：前面加 BEGIN { exit }、不带任何 -v、输入为空；END 照样执行。
    # 不能因为变量是空的就去打开名字为空的文件（12-23 Mini 老机型门禁因此失败：awk: can't open ''）
    { echo 'BEGIN { exit }'; sed -n '/^bat_cpu_who() {/,/^}/p' $E | sed -n "/awk -v prev=/,/}' 2>\/dev\/null/p" | sed "1s/.*awk -v prev=.* '//; \$s/}' 2>\/dev\/null\$/}/"; } > $T/p.awk
    o=$($AWKBIN -f $T/p.awk </dev/null 2>&1); [ -z "$o" ] && ok "$h: parse-only run (no variables) prints nothing" || bad "$h: parse-only run says: $o"
    rm -rf $T
done
[ $fail = 0 ] && echo "bat-cpu-who-test: PASS" || { echo "bat-cpu-who-test: FAIL"; exit 1; }
