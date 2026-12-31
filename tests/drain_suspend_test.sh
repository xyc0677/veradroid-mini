#!/bin/sh
# 休眠 / 冻结期间的耗电记录多带三样（#626 / #690 / #698：刚进休眠的头一个小时不省电，原因没找到；12-26 还被“解冻那一刻读到的
# 库仑计是旧值”骗过一次）：
#  1. 这一段里挂起成功 / 失败各多少次（挂起统计相减）；
#  2. 各段挂起从几点到几点、谁发起的（内核日志里的 PM: suspend entry / exit），冻结开始之前的不算；
#  3. 过一会儿再读一次库仑计补记一行；这期间电量计校正过要说明。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
run_one() { # $1 = 标签  $2 = energy.sh
    L=$1 E=$2
    { echo "t() { echo \"\$*\" >> $T/log; }"; sed -n '/^suspend_counts() {/,/^}/p;/^drain_mark() {/,/^}/p;/^drain_check() {/,/^}/p;/^bat_cc_now() {/,/^}/p' "$E"; } > $T/f.sh
    grep -q '^suspend_counts() {' $T/f.sh && grep -q '^bat_cc_now() {' $T/f.sh || { F "$L: cannot extract the functions"; return; }
    # suspend_counts：debugfs 那份、/sys/power 下那份、都没有
    printf 'success: 185\nfail: 675\nfailed_freeze: 675\n' > $T/ss
    o=$(VD_SUSPEND_STATS=$T/ss sh -c ". $T/f.sh; suspend_counts"); [ "$o" = "185 675" ] || F "$L: suspend_counts from debugfs: [$o]"
    mkdir -p $T/sd; echo 7 > $T/sd/success; echo 2 > $T/sd/fail
    o=$(VD_SUSPEND_STATS=$T/none VD_SUSPEND_DIR=$T/sd sh -c ". $T/f.sh; suspend_counts"); [ "$o" = "7 2" ] || F "$L: suspend_counts from /sys/power: [$o]"
    o=$(VD_SUSPEND_STATS=$T/none VD_SUSPEND_DIR=$T/none sh -c ". $T/f.sh; suspend_counts; echo rc=\$?"); [ "$o" = "rc=0" ] || F "$L: suspend_counts with nothing to read must print nothing: [$o]"
    # 整个过程。date 用替身：不带 -u 给秒数，带 -u 给冻结开始的 UTC 时刻（这里是 11:00:00，第一段挂起在它之前）
    rm -rf $T/w $T/x $T/sys; mkdir -p $T/w $T/x/ctl $T/sys; : > $T/log
    printf 'success: 10\nfail: 4\n' > $T/ss
    echo '[  100.000001] bd71827-power: curr:-90000, vbat:3860000, cc:0x2440000' > $T/dmesg       # 580 mAh
    W=$T/w X=$T/x SYS=$T/sys VD_SUSPEND_STATS=$T/ss VD_DMESG="cat $T/dmesg" DRAIN_RECHECK_S=1 DRAIN_HINT=0 UTC0="${3:-}" sh -c "
        date() { case \"\$*\" in *-u*) echo \"\$UTC0\" ;; *) echo \$NOW ;; esac; }; bat_level() { echo \$LV; }; bat_charging() { false; }
        . $T/f.sh
        NOW=1000000 LV=49; drain_mark; cat \$W/drain.mark > $T/mark
        printf 'success: 13\nfail: 6\n' > $T/ss
        cat >> $T/dmesg <<'EOD'
[221542.872430] .(1)[2797:powerd]PM: suspend entry 2026-12-26 10:54:29.694492441 UTC
[221542.972609] .(0)[2797:powerd]PM: suspend exit 2026-12-26 11:54:18.222889344 UTC
[221647.853744] .(1)[29710:echo]PM: suspend entry 2026-12-26 11:56:03.104025965 UTC
[221647.977614] .(0)[29710:echo]PM: suspend exit 2026-12-26 14:19:35.050964923 UTC
EOD
        NOW=1003600 LV=42; drain_check
        echo '[221700.000001] bd71827-power: curr:-9000, vbat:3761000, cc:0x1f90000' >> $T/dmesg
        echo '[221700.100001] bd71827-power: relaxed_ocv:3761 coulomb_cnt:505' >> $T/dmesg
        sleep 3; wait" 2>$T/err
    [ -s $T/err ] && F "$L: stderr: $(head -3 $T/err)"
    set -- $(cat $T/mark); [ "$#" = 7 ] && [ "$5" = 10 ] && [ "$6" = 4 ] && [ "$4" = 580 ] && [ "$7" = "-" ] || F "$L: drain.mark must carry the coulomb counter, the suspend counts and the gauge mark: [$(cat $T/mark)]"
    grep -q 'energy: frozen for 3600s, battery 49 -> 42 (7\.0 %/h, charging 0/0), coulomb counter 580 -> 580 mAh (0 mA average), suspends ok +3 failed +2; ' $T/log || F "$L: frozen line must carry the suspend counts: [$(cat $T/log)]"
    grep -q 'energy: coulomb counter read again: 580 -> 505 mAh over the 3600s frozen, 75 mA average (the gauge was recalibrated meanwhile' $T/log || F "$L: the coulomb counter must be read again later, with the recalibration note: [$(cat $T/log)]"
}
E=host/boot/lib/energy.sh
run_one mini $E ""
grep -q '; 2 suspend(s), UTC: powerd 10:54:29-11:54:18, echo 11:56:03-14:19:35$' $T/log || F "both suspends with who started them: [$(grep frozen $T/log)]"
run_one mini $E "2026-12-26 11:00:00"
grep -q '; 1 suspend(s), UTC: echo 11:56:03-14:19:35$' $T/log || F "suspends before the freeze must be left out: [$(grep frozen $T/log)]"
[ $fail = 0 ] && echo "=== drain_suspend_test: PASS ===" || { echo "=== drain_suspend_test: FAIL ==="; exit 1; }
