#!/bin/sh
# Unit tests for FB #325: singular /mnt/base-us/font compatibility in weread_fonts_bind, sysfont_host, sysfont_list, run_in_ns
set -e
cd "$(dirname "$0")/.." || exit 2
export WEREAD_FONTS_BIND=1     # 默认关（微信读书不读这个目录），这里打开了测
sh -n host/boot/lib/container.sh

T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

(
    R="$T/rootfs"
    VD="$T/vd"
    FONTS="$T/fonts"
    FONT="$T/font"
    SYSF="$T/sysf"
    mkdir -p "$R/data/media/0/WeRead/Fonts" "$VD/fonts" "$FONTS" "$FONT" "$SYSF"
    printf 'from-fonts' > "$FONTS/Same.ttf"
    printf 'from-font-same' > "$FONT/Same.ttf"
    printf 'from-font-only' > "$FONT/OnlySingular.otf"
    printf 'user-real-file' > "$R/data/media/0/WeRead/Fonts/UserOwned.ttf"
    printf 'from-font-owned' > "$FONT/UserOwned.ttf"

    : > "$T/mounts"
    mount() {
        if [ "$1" = "--bind" ]; then
            echo "$2 -> $3" >> "$T/mounts"
            cp -f "$2" "$3"
            return 0
        fi
        return 0
    }
    weread_font_mounted() { grep -qF " -> $1" "$T/mounts" 2>/dev/null; }

    . host/boot/lib/container.sh
    VD_USER_FONTS_DIR="$FONTS" VD_USER_FONT_ALT_DIR="$FONT" VD_SYS_FONTS_DIR="$SYSF" weread_fonts_bind

    # 1. Same.ttf prefers /fonts over /font
    [ "$(cat "$R/data/media/0/WeRead/Fonts/Same.ttf")" = "from-fonts" ] || { echo "FAIL: /fonts did not win over /font"; exit 1; }
    # 2. OnlySingular.otf from /font is bound
    [ "$(cat "$R/data/media/0/WeRead/Fonts/OnlySingular.otf")" = "from-font-only" ] || { echo "FAIL: OnlySingular.otf not bound from /font"; exit 1; }
    # 3. UserOwned.ttf (non-empty user file) is NEVER overwritten
    [ "$(cat "$R/data/media/0/WeRead/Fonts/UserOwned.ttf")" = "user-real-file" ] || { echo "FAIL: UserOwned.ttf was overwritten"; exit 1; }

    # 4. Symlink /font is ignored
    rm -rf "$R/data/media/0/WeRead/Fonts"/* "$T/mounts"; : > "$T/mounts"
    ln -s "$FONT" "$T/font-link"
    VD_USER_FONTS_DIR="$T/nonexistent" VD_USER_FONT_ALT_DIR="$T/font-link" VD_SYS_FONTS_DIR="$T/nonexistent2" weread_fonts_bind
    [ ! -s "$T/mounts" ] || { echo "FAIL: symlink /font should be ignored"; exit 1; }

    # 5. sysfont_host maps KindleUserFont
    [ "$(sysfont_host /data/media/0/KindleUserFont/MyFont.ttf)" = "/mnt/base-us/font/MyFont.ttf" ] || { echo "FAIL: sysfont_host KindleUserFont"; exit 1; }
)

grep -q '"/mnt/base-us/font|/data/media/0/KindleUserFonts"' host/boot/lib/container.sh || { echo "FAIL: sysfont_list missing /mnt/base-us/font"; exit 1; }
grep -q 'elif \[ -d /mnt/base-us/font \]' host/boot/lib/container.sh || { echo "FAIL: run_in_ns missing /mnt/base-us/font fallback"; exit 1; }
echo "PASS font_singular (mini)"
