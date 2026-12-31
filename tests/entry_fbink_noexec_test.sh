#!/bin/sh
# 书库里的“卸载”“排障”入口画提示用的 screen()：用户存储 noexec（开机后还没启动过 Mini）时 $VD/bin/fbink 原地跑不了，
# 要拷到内存盘再跑，不然没装别的 fbink 的机器只剩 eips 的英文（12-23 在 kv-5136 模拟器上查明，同 boot/library-update.sh）。
cd "$(dirname "$0")/.." || exit 2
fail=0; F() { echo "FAIL $*"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cmp -s installer/VeraDroid-Mini-Repair.sh host/boot/repair/VeraDroid-Mini-Repair.sh || F "the two Repair.sh copies differ"
# 假 fbink：从 */vd/bin/ 里跑就像 noexec 一样失败；别处能跑，把要画的字记下来
mkdir -p "$T/vd/bin" "$T/bin"
printf '#!/bin/sh\ncase "$0" in */vd/bin/*) echo "Permission denied" >&2; exit 126 ;; esac\n[ "$1" = -e ] && exit 0\nfor a; do :; done; printf "%%s\\n" "$a" >> "%s/screen"\n' "$T" > "$T/vd/bin/fbink"
printf '#!/bin/sh\necho "eips $*" >> "%s/eips"\n' "$T" > "$T/bin/eips"; chmod 755 "$T/vd/bin/fbink" "$T/bin/eips"
FONT=$T/font.ttf; : > "$FONT"
for f in installer/VeraDroid-Mini-Uninstall.sh installer/VeraDroid-Mini-Repair.sh; do
    rm -f "$T/screen" "$T/eips" "$T/tmpfbink"
    { echo "VD=$T/vd"; sed -n '/^screen() {/,/^}/p' "$f" | sed "s#/usr/java/lib/fonts/STHeitiMedium.ttf#$FONT#"; echo 'screen "中文提示" "English"; screen "第二屏" "second"'; } > "$T/s.sh"
    ( PATH=$T/bin:/usr/bin:/bin; export PATH; VD_FBINK_TMP=$T/tmpfbink sh "$T/s.sh" ) >/dev/null 2>&1
    grep -q '中文提示' "$T/screen" 2>/dev/null && grep -q '第二屏' "$T/screen" || F "$f: Chinese should be drawn through the tmpfs copy: $(cat "$T/screen" "$T/eips" 2>/dev/null | tr '\n' ' ')"
    grep -q 'eips 1 ' "$T/eips" 2>/dev/null && F "$f: must not fall back to eips text"
    [ -x "$T/tmpfbink" ] || F "$f: the copy should be at \$VD_FBINK_TMP"
done
[ "$fail" = 0 ] && echo "PASS entry_fbink_noexec_test"
exit "$fail"
