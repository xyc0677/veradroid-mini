#!/bin/sh
# #666：微信读书字体目录除了 Kindle 系统字体（中文只有黑体、宋体），还接 Kindle 里另外下载的字体包
# （/var/local/font/mnt/<语言>_font/fonts：圆体 STYuan、楷体 STKai）。粗体不接；系统目录里同名的优先；软链目录不进；跑两次不重复。
cd "$(dirname "$0")/.." || exit 2
export WEREAD_FONTS_BIND=1     # 默认关（微信读书不读这个目录），这里打开了测
fail=0
F() { echo "FAIL $*"; fail=1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
C=host/boot/lib/container.sh
for fn in weread_sysfont_exclude weread_sysfont_cjk weread_sysfont_latin weread_font_mounted weread_font_bind_one weread_fonts_bind; do
    sed -n "/^$fn() {/,/^}/p" $C
done > "$T/f.sh"
grep -q '^weread_fonts_bind() {' "$T/f.sh" && grep -q '^weread_font_bind_one() {' "$T/f.sh" || { echo "FAIL cannot extract the font functions"; exit 1; }
mkdir -p "$T/r/data/media/0/WeRead/Fonts" "$T/sys" "$T/dl/zh-Hans_font/fonts" "$T/evil/fonts"
for f in STHeitiMedium.ttf STSongMedium.ttf Bookerly-Regular.ttf; do echo "sys-$f" > "$T/sys/$f"; done
for f in STYuanMedium.ttf STYuanBold.ttf STKaiMedium.ttf STSongMedium.ttf notes.txt; do echo "dl-$f" > "$T/dl/zh-Hans_font/fonts/$f"; done
echo evil > "$T/evil/fonts/STFangsongMedium.ttf"; ln -s "$T/evil" "$T/dl/evil_font" 2>/dev/null || true       # 挂载点那一层是软链
mkdir -p "$T/dl/link_font"; ln -s "$T/evil/fonts" "$T/dl/link_font/fonts" 2>/dev/null || true                    # fonts 本身是软链
: > "$T/mounts"; : > "$T/log"
(
    R="$T/r"; VD_SYS_FONTS_DIR="$T/sys"; VD_USER_FONTS_DIR="$T/nouser"; VD_USER_FONT_ALT_DIR="$T/nouser2"; VD_DL_FONTS_DIR="$T/dl"; VD_MOUNTS="$T/mounts"
    . "$T/f.sh"
    mount() {
        if [ "$1" = "--bind" ]; then echo "BIND $2 -> $3" >> "$T/log"; cp "$2" "$3"; echo "/dev/loop0 $3 ext4 rw 0 0" >> "$T/mounts"; return 0; fi
        [ "$1" = "-o" ] && return 0
        return 1
    }
    weread_fonts_bind; weread_fonts_bind
)
grep -q "BIND $T/dl/zh-Hans_font/fonts/STYuanMedium.ttf -> $T/r/data/media/0/WeRead/Fonts/STYuanMedium.ttf" "$T/log" || F "STYuanMedium from the downloaded pack not bound: $(cat "$T/log")"
grep -q "BIND $T/dl/zh-Hans_font/fonts/STKaiMedium.ttf ->" "$T/log" || F "STKaiMedium from the downloaded pack not bound"
[ "$(grep -c "STYuanMedium.ttf" "$T/log")" = 1 ] || F "downloaded font bound more than once"
grep -q "STYuanBold\|notes.txt\|evil\|link_font\|STFangsong" "$T/log" && F "bold / non-font / symlinked dir must not be bound: $(cat "$T/log")"
grep -q "BIND $T/sys/STSongMedium.ttf ->" "$T/log" || F "system STSongMedium not bound"
grep -q "BIND $T/dl/zh-Hans_font/fonts/STSongMedium.ttf" "$T/log" && F "the system font of the same name must win over the pack"
grep -q "BIND $T/sys/Bookerly-Regular.ttf ->" "$T/log" || F "latin system fonts must still be bound after the pack"
[ $fail = 0 ] && echo "=== weread_dlfonts_test: PASS ===" || { echo "=== weread_dlfonts_test: FAIL ==="; exit 1; }
