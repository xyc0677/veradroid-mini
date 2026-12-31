#!/bin/sh
# Kindle 设了锁屏密码时的唤醒（KS3 5.20.2 模拟器实测的事件顺序）：按电源键后 powerd 只发 goingToPasswdDlg、state 变 active，
# 密码输对才发 outOfScreenSaver；VeraDroid 在前台时密码框被挡着，那个事件等不到。以前只能等轮询那一轮 sleep（最长 20 秒）睡完。
# 用法：sh tests/wake-passcode-test.sh [sleep.sh ...]   默认测仓库里的全部
cd "$(dirname "$0")/.." || exit 2
command -v perl >/dev/null 2>&1 || { echo "wake-passcode-test: skipped (no perl)"; exit 0; }
[ $# -gt 0 ] || set -- $(ls host/*/boot/lib/sleep.sh host/boot/lib/sleep.sh 2>/dev/null)
R=$(mktemp -d "${TMPDIR:-/tmp}/vd-wakepin.XXXXXX") || exit 2
trap 'rm -rf "$R"' EXIT
kt() { for kt_c in $(ps -axo pid=,ppid= | awk -v p="$1" '$2 == p { print $1 }'); do ( kt $kt_c ); done; kill $1 2>/dev/null; }   # 连子进程一起结束：只杀外层的话事件监听那几个会一直留着
now() { perl -MTime::HiRes=time -e 'printf "%.2f\n", time'; }
one() { # sleep.sh 序号
    T=$R/$2; W=$T/w; X=$T/x; VD=$T/vd; SYS=$T/sys; LOG=$T/log; mkdir -p "$T/bin" "$W" "$X/ctl" "$VD" "$SYS"; export W X VD SYS LOG
    printf '#!/bin/sh\ncase "$*" in *isScreenSaver*) exit 1 ;; esac\ncat "%s/state"\n' "$T" > "$T/bin/lipc-get-prop"
    printf '#!/bin/sh\nwhile [ ! -f "%s/stop" ]; do\n  if [ -s "%s/ev" ]; then e=$(cat "%s/ev"); case ",$2," in *",$e,"*) echo "$e"; exit 0 ;; esac; fi\n  sleep 0.2\ndone\nexit 1\n' "$T" "$T" "$T" > "$T/bin/lipc-wait-event"
    printf '#!/bin/sh\nperl -e "select(undef,undef,undef,\$ARGV[0]/1000000)" "${1:-0}"\n' > "$T/bin/usleep"
    chmod +x "$T/bin/"*; PATH="$T/bin:$PATH"
    echo screenSaver > "$T/state"; : > "$T/ev"; : > "$T/applied"
    t() { :; }; freezer_state() { echo THAWED; }; kindle_ui_mode() { echo stop; }
    vd_timeout() { vt_s=$1; shift; perl -e 'alarm shift; exec @ARGV' "$vt_s" "$@"; }
    . "$1"
    sleep_plog() { :; }
    sleep_apply() { echo "$(now) $1" >> "$T/applied"; echo "$1" > "$W/sleep.cur"; case "$1" in saver) : > "$W/saver_frozen" ;; active) rm -f "$W/saver_frozen" ;; esac; }
    ( sleep_watch ) </dev/null >/dev/null 2>&1 & w=$!; echo $w > "$W/sleep.pid"
    sleep 7                                     # 过了开头几次快轮询，进到 20 秒一次的慢轮询
    t0=$(now); echo active > "$T/state"; echo goingToPasswdDlg > "$T/ev"
    i=0; while [ $i -lt 120 ]; do grep -q " active" "$T/applied" && break; sleep 0.2; i=$((i + 1)); done
    t1=$(awk '$2 == "active" { print $1; exit }' "$T/applied")
    rm -f "$W/sleep.pid"; : > "$T/stop"; kt $w
    [ -n "$t1" ] || { echo "FAIL $1: 24 秒都没醒"; return 1; }
    d=$(perl -e "printf '%.1f', $t1 - $t0"); perl -e "exit($d <= 2.5 ? 0 : 1)" && echo "ok   $1: ${d} 秒醒来" || { echo "FAIL $1: ${d} 秒才醒"; return 1; }
}
n=0; for s in "$@"; do n=$((n + 1)); case $s in /*|*/*) ;; *) s=./$s ;; esac; ( one "$s" $n; echo $? > "$R/rc.$n" ) > "$R/out.$n" 2>/dev/null & done; wait
cat "$R"/out.*; f=0; for r in "$R"/rc.*; do [ "$(cat "$r")" = 0 ] || f=1; done
[ $f = 0 ] && echo WAKE_PASSCODE_ALL_PASSED; exit $f
