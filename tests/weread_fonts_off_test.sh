#!/bin/sh
# weread_fonts_bind 默认什么都不做（微信读书 1.9.7 / 2.0.4 / 2.1.2 都不读 WeRead/Fonts，挂了白费开机时间）；WEREAD_FONTS_BIND=1 才建目录
cd "$(dirname "$0")/.." || exit 2
rc=0
for C in host/boot/lib/container.sh host/pw6/boot/lib/container.sh host/k49/boot/lib/container.sh host/legacy/boot/lib/container.sh; do
    [ -f "$C" ] || continue
    T=$(mktemp -d "${TMPDIR:-/tmp}/vd-wfoff.XXXXXX") || exit 2; mkdir -p "$T/fonts" "$T/r"; : > "$T/fonts/a.ttf"
    sed -n '/^weread_fonts_bind() {/,/^}/p' "$C" > "$T/f.sh"
    ( R=$T/r; VD_USER_FONTS_DIR=$T/fonts; VD_SYS_FONTS_DIR=$T/no; VD_DL_FONTS_DIR=$T/no; . "$T/f.sh"
      weread_font_bind_one() { :; }; weread_font_mounted() { return 1; }; t() { :; }
      unset WEREAD_FONTS_BIND; weread_fonts_bind; [ ! -e "$R/data" ] || { echo "FAIL $C: 默认还在建 WeRead/Fonts"; exit 1; }
      WEREAD_FONTS_BIND=1; weread_fonts_bind; [ -d "$R/data/media/0/WeRead/Fonts" ] || { echo "FAIL $C: 打开开关也没建"; exit 1; } ) || rc=1
    rm -rf "$T"
done
[ $rc = 0 ] && echo "weread-fonts-off: PASS"; exit $rc
