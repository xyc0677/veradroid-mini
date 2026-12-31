#!/bin/sh
# 极速面板开着时，核对（sleep_reconcile）不能把它的 ctl/sleep 当成“屏保卡住”删掉并整屏全刷（走查 12-24：面板画出来十几秒后
# 被整页盖掉，触摸还被面板占着）。面板进程不在了（残留的 pid 文件）、或真有屏保残留标记时照旧处理。
# 用法：sh tests/sleep_panel_lock_test.sh   全过返回 0
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
run_case() { # 名字 期望(apply|quiet)
    T=$(mktemp -d); W=$T/w; X=$T/x; mkdir -p $W $X/ctl
    CASE=$1 WANT=$2 W=$W X=$X REPO_DIR=$REPO_DIR sh -c '
        t() { :; }
        . "$REPO_DIR/host/boot/lib/sleep.sh"
        sleep_raw_state() { echo active; }
        sleep_state() { echo active; }
        bat_charging() { return 1; }
        freezer_state() { echo THAWED; }
        sleep_plog() { :; }; usleep() { :; }; sleep() { :; }
        sleep_apply() { echo "APPLY $1"; }
        echo active > $W/sleep.cur; : > $X/ctl/sleep
        case "$CASE" in
            panel_alive) echo $$ > $W/minipanel.pid ;;                                  # 面板进程活着
            panel_dead) echo 999999 > $W/minipanel.pid ;;                               # pid 文件是残留
            no_panel) ;;                                                                # 没有面板：ctl/sleep 是屏保留下的
            panel_and_saver) echo $$ > $W/minipanel.pid; : > $W/saver_frozen ;;          # 面板活着，但真有屏保残留
            panel_garbage) echo "abc" > $W/minipanel.pid ;;                             # pid 文件内容坏了
        esac
        out=$(sleep_reconcile)
        case "$out" in *"APPLY active"*) got=apply ;; *) got=quiet ;; esac
        [ "$got" = "$WANT" ] && echo "PASS $CASE ($got)" || echo "FAIL $CASE: want $WANT got $got [$out]"
        [ "$CASE" != panel_alive ] || { [ -f $X/ctl/sleep ] && echo "PASS panel_alive keeps ctl/sleep" || echo "FAIL panel_alive: ctl/sleep removed"; }
    ' > $T/res 2>&1
    cat $T/res
    PASS=$((PASS + $(grep -c "^PASS" $T/res))); FAIL=$((FAIL + $(grep -c "^FAIL" $T/res)))
    grep -q "^PASS\|^FAIL" $T/res || { echo "FAIL $1: no result"; FAIL=$((FAIL + 1)); }
    rm -rf "$T"
}
run_case panel_alive quiet
run_case panel_dead apply
run_case no_panel apply
run_case panel_and_saver apply
run_case panel_garbage apply
# ---- 看门狗的 wd_thaw_guard：sleep_reconcile 放过以后，它照样把面板盖掉（走查 12-24，6 次全中）----
wd_case() { # 名字 期望(clear|keep)
    T=$(mktemp -d); W=$T/w; X=$T/x; mkdir -p $W $X/ctl
    CASE=$1 WANT=$2 W=$W X=$X FZ=$T/fz REPO_DIR=$REPO_DIR sh -c '
        t() { :; }
        . "$REPO_DIR/host/boot/lib/watchdog.sh" 2>/dev/null
        freezer_state() { echo THAWED; }
        android_thaw() { :; }
        epd_send() { echo "EPD $1"; }
        echo active > $W/sleep.cur; : > $X/ctl/sleep
        case "$CASE" in
            wd_panel_alive) echo $$ > $W/minipanel.pid ;;
            wd_panel_dead) echo 999999 > $W/minipanel.pid ;;
            wd_no_panel) ;;
        esac
        out=$(wd_thaw_guard)
        if [ -f $X/ctl/sleep ]; then got=keep; else got=clear; fi
        case "$out" in *"EPD FULL"*) [ "$got" = clear ] || got="keep+FULL" ;; esac
        [ "$got" = "$WANT" ] && echo "PASS $CASE ($got)" || echo "FAIL $CASE: want $WANT got $got [$out]"
    ' > $T/res 2>&1
    cat $T/res
    PASS=$((PASS + $(grep -c "^PASS" $T/res))); FAIL=$((FAIL + $(grep -c "^FAIL" $T/res)))
    grep -q "^PASS\|^FAIL" $T/res || { echo "FAIL $1: no result"; FAIL=$((FAIL + 1)); }
    rm -rf "$T"
}
wd_case wd_panel_alive keep
wd_case wd_panel_dead clear
wd_case wd_no_panel clear
# ---- 息屏时关掉面板：只结束交互面板进程，留记号；没有面板进程时不留记号 ----
T=$(mktemp -d); W=$T/w; mkdir -p $W $T/bin
printf '#!/bin/sh\nexec sleep 30\n' > $T/bin/vdminipanel; chmod 755 $T/bin/vdminipanel
( exec $T/bin/vdminipanel panel --touch x ) 2>/dev/null & FAKE=$!     # 一个活着的进程，充当面板程序
sleep 1
res=$(W=$W FAKE=$FAKE REPO_DIR=$REPO_DIR sh -c '
    t() { echo "LOG $*"; }
    . "$REPO_DIR/host/boot/lib/sleep.sh"
    pidof() { echo "$FAKE"; }
    sleep_np_cmdline() { echo "/x/vdminipanel panel --touch x "; }      # 假装这个进程的命令行是交互面板
    echo $$ > $W/minipanel.pid
    sleep_np_close
    [ -f $W/minipanel.saver ] && echo MARK || echo NOMARK
' 2>&1)
sleep 1
if kill -0 $FAKE 2>/dev/null; then echo "FAIL np_close: the panel process is still alive [$res]"; FAIL=$((FAIL + 1)); kill $FAKE 2>/dev/null
else case "$res" in *MARK*) case "$res" in *NOMARK*) echo "FAIL np_close: no marker [$res]"; FAIL=$((FAIL + 1)) ;; *) echo "PASS np_close kills the panel and leaves the marker"; PASS=$((PASS + 1)) ;; esac ;; *) echo "FAIL np_close [$res]"; FAIL=$((FAIL + 1)) ;; esac; fi
res=$(W=$W REPO_DIR=$REPO_DIR sh -c '
    t() { :; }
    . "$REPO_DIR/host/boot/lib/sleep.sh"
    pidof() { return 1; }; ps() { :; }
    rm -f $W/minipanel.saver; echo 999999 > $W/minipanel.pid
    sleep_np_close
    [ -f $W/minipanel.saver ] && echo MARK || echo NOMARK
' 2>&1)
[ "$res" = NOMARK ] && { echo "PASS np_close leaves no marker when no panel process is running"; PASS=$((PASS + 1)); } || { echo "FAIL np_close stale marker [$res]"; FAIL=$((FAIL + 1)); }
rm -rf "$T"
grep -q 'if \[ -f "\$W/minipanel.saver" \]; then' "$REPO_DIR/host/boot/lib/nativepanel.sh" && grep -q 'rm -f "\$W/minipanel.saver" .*# 上一次留下的' "$REPO_DIR/host/boot/lib/nativepanel.sh" \
    && { echo "PASS nativepanel.sh honours and clears the marker"; PASS=$((PASS + 1)); } || { echo "FAIL nativepanel.sh marker handling"; FAIL=$((FAIL + 1)); }
grep -q '        sleep_np_close$' "$REPO_DIR/host/boot/lib/sleep.sh" && { echo "PASS the saver path closes the panel first"; PASS=$((PASS + 1)); } || { echo "FAIL the saver path does not call sleep_np_close"; FAIL=$((FAIL + 1)); }
# ---- #625（走查 12-24 复现 A）：面板开着、并不是从屏保出来时又来一次 active（powerd 答得慢、迟到的 outOfScreenSaver、
# 休眠监视被重启）：不能删面板的锁、不能整屏全刷。面板进程不在了、或真从屏保出来时照旧处理 ----
act_case() { # 名字 期望(keep|clear)
    T=$(mktemp -d); W=$T/w; X=$T/x; mkdir -p $W $X/ctl
    CASE=$1 WANT=$2 W=$W X=$X REPO_DIR=$REPO_DIR sh -c '
        t() { echo "LOG $*"; }
        . "$REPO_DIR/host/boot/lib/sleep.sh"
        tm_now() { TM_NOW=1; }; tm_log() { :; }; freezer_state() { echo THAWED; }
        epd_send() { echo "EPD $*" >> $W/epd.calls; }; android_thaw() { :; }; android_thaw_staged() { :; }
        sleep_plog() { :; }; sleep_test_note() { :; }; usleep() { :; }; sleep() { :; }
        : > $X/ctl/sleep
        case "$CASE" in
            act_panel_alive) echo active > $W/sleep.cur; echo $$ > $W/minipanel.pid ;;
            act_panel_alive_nocur) echo $$ > $W/minipanel.pid ;;                            # 休眠监视重启后 sleep.cur 被删
            act_panel_dead) echo active > $W/sleep.cur; echo 999999 > $W/minipanel.pid ;;
            act_from_saver) echo saver > $W/sleep.cur; echo $$ > $W/minipanel.pid ;;         # 真从屏保出来
            act_saver_frozen) echo active > $W/sleep.cur; : > $W/saver_frozen; echo $$ > $W/minipanel.pid ;;
        esac
        sleep_apply_body active >/dev/null 2>&1
        if [ -f $X/ctl/sleep ] && ! grep -q "^EPD FULL" $W/epd.calls 2>/dev/null; then got=keep; else got=clear; fi
        [ "$got" = "$WANT" ] && echo "PASS $CASE ($got)" || echo "FAIL $CASE: want $WANT got $got (lock=$([ -f $X/ctl/sleep ] && echo y || echo n) epd=$(cat $W/epd.calls 2>/dev/null | tr "\n" " "))"
    ' > $T/res 2>&1
    grep "^PASS\|^FAIL" $T/res
    PASS=$((PASS + $(grep -c "^PASS" $T/res))); FAIL=$((FAIL + $(grep -c "^FAIL" $T/res)))
    grep -q "^PASS\|^FAIL" $T/res || { echo "FAIL $1: no result"; cat $T/res | head -5; FAIL=$((FAIL + 1)); }
    rm -rf "$T"
}
act_case act_panel_alive keep
act_case act_panel_alive_nocur keep
act_case act_panel_dead clear
act_case act_from_saver clear
act_case act_saver_frozen clear
echo "=== sleep_panel_lock_test: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
