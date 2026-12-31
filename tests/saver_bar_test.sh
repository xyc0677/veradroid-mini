#!/bin/sh
# 透明息屏的锁屏栏（#758）：文字按语言、日期去前导零；关掉 / 没有 fbink 时不画
cd "$(dirname "$0")/.." || exit 1
rc=0; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for f in host; do
    L=$f/boot/lib/sleep.sh
    sed -n '/^saver_bar_text() {/,/^}/p;/^saver_bar() {/,/^}/p' $L > "$T/f.sh"
    got=$(sh -c '. "$1"; saver_bar_text 01 09 7 00:33; vd_lang() { echo en; }; saver_bar_text 12 29 2 08:05; vd_lang() { echo ja; }; saver_bar_text 12 28 1 23:59' x "$T/f.sh")
    want="已锁屏 · 1月9日 星期日 00:33
Locked · Tue 12/29 08:05
ロック中 · 12月28日（月）23:59"
    [ "$got" = "$want" ] || { echo "FAIL $L text: $got"; rc=1; }
    printf '#!/bin/sh\n[ "$1" = -e ] && { echo "viewWidth=1072;viewHeight=1448;x=1"; exit 0; }\necho "$*" >> "%s/calls"\n' "$T" > "$T/fbink"; chmod 755 "$T/fbink"; : > "$T/font"
    run() { : > "$T/calls"; printf '%s\n' "$1" > "$T/settings.conf"; SYS=$T FBINK=$2 KFONT=$T/font sh -c 't() { :; }; . "$1"; saver_bar' x "$T/f.sh"; wc -l < "$T/calls" | tr -d ' '; }
    [ "$(run A=1 "$T/fbink")" = 1 ] || { echo "FAIL $L not drawn"; rc=1; }
    grep -q 'top=1401,bottom=0' "$T/calls" || { echo "FAIL $L geometry: $(cat "$T/calls")"; rc=1; }
    [ "$(run KFB_SAVER_BAR=0 "$T/fbink")" = 0 ] || { echo "FAIL $L drawn though off"; rc=1; }
    [ "$(run A=1 "$T/none")" = 0 ] || { echo "FAIL $L without fbink"; rc=1; }
    [ "$(grep -c 'saver_bar$\|{ saver_bar;' $L)" = 2 ] || { echo "FAIL $L call sites"; rc=1; }
done
[ $rc = 0 ] && echo "saver_bar: ok"; exit $rc
