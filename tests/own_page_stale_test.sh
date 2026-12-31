#!/bin/sh
# 启动途中画过我们自己的提示页（扩大存储空间……）时，framework_stop 存下来的不是 Kindle 的画面：
# 要做记号，回 Kindle 时不写回它，清屏后让 X 整屏重画（12-29 PW5 模拟器：退出时又闪出“正在扩大存储空间”）。
cd "$(dirname "$0")/.." || exit 1
F=host/boot/lib/framework.sh; C=host/boot/lib/common.sh; fail=0
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; mkdir -p $T/sys $T/fw $T/w
[ "$(grep -c '^splash() { OWN_PAGE=1;\|^    t "notice: $2"; OWN_PAGE=1$' $C)" = 2 ] && ok "splash and vd_notice record it" || bad "splash / vd_notice do not record it"
awk '/^    rm -f \$SYS\/kindle-screen.stale$/ { on = 1 } on { print } on && /^    OWN_PAGE=$/ { exit }' $F > $T/mark.sh
[ -s $T/mark.sh ] || bad "mark block not found"
m() { SYS=$T/sys OWN_PAGE=$1 sh -c 't() { :; }; . "$1"' x $T/mark.sh; }
m 1; [ -f $T/sys/kindle-screen.stale ] && ok "notice shown: marked" || bad "notice shown but not marked"
m ""; [ ! -f $T/sys/kindle-screen.stale ] && ok "normal start: old mark cleared" || bad "mark kept on a normal start"
# 写回：有记号就不写
awk '/^fw_fb_restore\(\)/ { on = 1 } on { print } on && /^}/ { exit }' $F > $T/r.sh
r() { SYS=$T/sys FWD=$T/fw W=$T/w FB=$T/nofb FB_DEV=$T/dev FBINK= sh -c 't() { :; }; fb_geom() { FB_STRIDE=4; FB_ROWS=2; FB_PANY=0; FB_ROT=; }; . "$1"; fw_fb_restore' x $T/r.sh; }
echo "4 0 2" > $T/fw/geom; printf 'KINDLE12' > $T/sys/kindle-screen.raw
: > $T/dev; r; [ "$(cat $T/dev)" = KINDLE12 ] && ok "no mark: Kindle picture written back" || bad "Kindle picture not written back"
: > $T/dev; : > $T/sys/kindle-screen.stale; r; [ ! -s $T/dev ] && ok "mark: not written back" || bad "our notice was written back"
c=$(grep -n '^    fw_fb_restore$' $F | cut -d: -f1); a=$(awk -v n="$c" 'NR > n && /killall -CONT awesome/ { print NR; exit }' $F); x=$(awk -v n="$c" 'NR > n && /DISPLAY=:0 xrefresh/ { print NR; exit }' $F)
[ -n "$x" ] && [ "$x" -gt "$a" ] && [ $((x - a)) -le 4 ] && ok "X redraws after awesome is running" || bad "xrefresh position ($c $a $x)"
[ $fail = 0 ] && echo "own_page_stale_test: PASS" || { echo "own_page_stale_test: FAIL"; exit 1; }
