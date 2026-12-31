#!/bin/sh
# 系统字体（反馈 #424，R54）：
#  1. container.sh 的 sysfont_prepare：默认“补字”（SYSTEM_FONT_MODE=fallback）只在 fonts.xml 最后加一个无名回退家族，原文件其余一字不差；
#     replace = 原来的整体替换（sans-serif 第一个字体换成它）；连续两次没开机完成自动退回原样字体（sysfont.bad）的保险两种方式都在；
#  2. sysfont_host 认 Kindle 存储的 fonts 文件夹（KindleUserFonts）；sysfont_list 给面板列候选（只列认得的字体，跳过坏的 / 带引号的）；
#  3. settings.sh：SYSTEM_FONT_MODE 默认 fallback、白名单只收 fallback / replace、发布给面板、改方式时清掉开不了机的记录；cmd.sh 有 fontlist；
#  4. MiniStub：SysFont（有 JDK 时跑 tests-jvm/SysFontTest）、面板接上、versionCode ≥ 32；不打包任何字体文件。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
CT=host/boot/lib/container.sh
ST=host/boot/lib/settings.sh
M=android/MiniStub
S=$M/src/com/veradroid/mini

T=$(mktemp -d /tmp/sysfont-test.XXXXXX)
trap 'rm -rf "$T"' EXIT
fns() { for fn in "$@"; do awk -v f="$fn" '$0 ~ "^" f "\\(\\) \\{" { p = 1 } p { print } p && /^}/ { exit }' "$CT"; done; }
fns sysfont_host sysfont_ok sysfont_hdr_ok sysfont_xml_fallback sysfont_be sysfont_cjk sysfont_prepare sysfont_list > "$T/lib.sh"
for fn in sysfont_host sysfont_ok sysfont_hdr_ok sysfont_xml_fallback sysfont_be sysfont_cjk sysfont_prepare sysfont_list; do
    grep -q "^$fn() {" "$T/lib.sh" || F "container.sh: no $fn"
done

VD=$T/vd; SYS=$T/sys; W=$T/w; R=$T/root; X=$T/x
mkdir -p $VD/fonts $SYS $W $R/system/etc $R/system/fonts $X/ctl
t() { echo "$*" >> "$T/log"; }
# 假字体：TrueType 头 + 20 KB
mkfont() { { printf '\000\001\000\000'; head -c 20480 /dev/zero; } > "$1"; }
mkfont "$VD/fonts/NotoSansSymbols2-Regular.ttf"
mkfont "$VD/fonts/京华 老宋体.otf"
printf 'tiny' > "$VD/fonts/tiny.ttf"
mkfont "$VD/fonts/bad'name.ttf"
{ printf 'XXXX'; head -c 20480 /dev/zero; } > "$VD/fonts/notafont.ttf"
mkfont "$VD/fonts/readme.txt"
cat > $R/system/etc/fonts.xml <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<familyset version="22">
    <family name="sans-serif">
        <font weight="100" style="normal">Roboto-Thin.ttf</font>
        <font weight="400" style="normal">Roboto-Regular.ttf</font>
    </family>
    <alias name="arial" to="sans-serif" />
    <family name="serif">
        <font weight="400" style="normal">NotoSerif-Regular.ttf</font>
    </family>
    <family lang="zh-Hans">
        <font weight="400" style="normal" index="2">NotoSansCJK-Regular.ttc</font>
    </family>
    <family>
        <font weight="400" style="normal">NotoSansSymbols-Regular-Subsetted.ttf</font>
    </family>
</familyset>
XML
. "$T/lib.sh"
REF='../../dev/vdfont/system.ttf'

# --- 1a. 补字（默认，没设 SYSTEM_FONT_MODE）
SYSTEM_FONT=/data/media/0/Fonts/NotoSansSymbols2-Regular.ttf
unset SYSTEM_FONT_MODE
sysfont_prepare
O=$W/sysfont/fonts.xml
[ -s $O ] || F "fallback: no fonts.xml generated"
[ "$(cat $W/sysfont/mode 2>/dev/null)" = fallback ] || F "fallback: mode file not fallback"
[ "$(cat $W/sysfont/src 2>/dev/null)" = "$VD/fonts/NotoSansSymbols2-Regular.ttf" ] || F "fallback: wrong src"
# 原文件除最后一行外一字不差，最后一个家族是它，且只出现一次
n=$(wc -l < $R/system/etc/fonts.xml | tr -d ' ')
head -n $((n - 1)) $R/system/etc/fonts.xml > $T/orig.head
head -n $((n - 1)) $O | cmp -s - $T/orig.head || F "fallback: original families changed"
[ "$(grep -c "$REF" $O)" = 1 ] || F "fallback: font must appear exactly once"
tail -n 4 $O | tr -d '\n ' | grep -q "<family><fontweight=\"400\"style=\"normal\">$REF</font></family></familyset>" || F "fallback: not appended as last unnamed family: $(tail -n 4 $O)"
sed -n '/name="sans-serif"/,/<\/family>/p' $O | grep -q "$REF" && F "fallback: sans-serif must stay stock"
[ "$(grep -c '</familyset>' $O)" = 1 ] || F "fallback: familyset closed more than once"
[ "$(sed -n 1p $SYS/sysfont.try)" = 1 ] || F "fallback: try counter not armed"
# otf：引用 system.otf
SYSTEM_FONT="/data/media/0/Fonts/京华 老宋体.otf"; rm -f $SYS/sysfont.try
sysfont_prepare
grep -q '../../dev/vdfont/system.otf' $W/sysfont/fonts.xml || F "fallback: otf must map to system.otf"

# --- 1b. 整体替换
SYSTEM_FONT=/data/media/0/Fonts/NotoSansSymbols2-Regular.ttf; SYSTEM_FONT_MODE=replace; rm -f $SYS/sysfont.try
sysfont_prepare
[ "$(cat $W/sysfont/mode 2>/dev/null)" = replace ] || F "replace: mode file not replace"
sed -n '/name="sans-serif"/,/<\/family>/p' $W/sysfont/fonts.xml | sed -n 2p | grep -q "$REF" || F "replace: sans-serif first font must be the chosen one"
grep -q 'lang="zh-Hans"' $W/sysfont/fonts.xml || F "replace: zh-Hans family missing"
# --- 1b2. 整体替换 + 中文字体（#433 KPW3 引号和字叠在一起）：sans-serif（Roboto）一字不动，西文和弯引号照旧；
#          三个语言家族（zh-Hans / zh-Hant / ja）紧跟在 sans-serif 后面指向所选字体。西文字体（OS/2 没有 CJK 位）照旧整体替换（上面 1b）
# 假中文字体：TrueType 头 + 一张表（OS/2，偏移 28），OS/2 第 46 个字节 = 0x08（ulUnicodeRange 第 59 位：CJK 统一汉字）
mkcjk() { { printf '\000\001\000\000\000\001\000\000\000\000\000\000OS/2\000\000\000\000\000\000\000\034\000\000\000\140'
            head -c 46 /dev/zero; printf "\\$2"; head -c 20480 /dev/zero; } > "$1"; }
mkcjk "$VD/fonts/cjk.ttf" 010
mkcjk "$VD/fonts/latin-os2.ttf" 000
sysfont_cjk "$VD/fonts/cjk.ttf" || F "sysfont_cjk: CJK bit not recognised"
sysfont_cjk "$VD/fonts/latin-os2.ttf" && F "sysfont_cjk: font without the CJK bit taken as CJK"
sysfont_cjk "$VD/fonts/NotoSansSymbols2-Regular.ttf" && F "sysfont_cjk: font without OS/2 taken as CJK"
SYSTEM_FONT=/data/media/0/Fonts/cjk.ttf; SYSTEM_FONT_MODE=replace; rm -f $SYS/sysfont.try; : > "$T/log"
sysfont_prepare
O=$W/sysfont/fonts.xml
[ "$(cat $W/sysfont/mode 2>/dev/null)" = replace ] || F "replace+CJK: mode file not replace"
sed -n '/name="sans-serif"/,/<\/family>/p' $O > $T/ss.new
sed -n '/name="sans-serif"/,/<\/family>/p' $R/system/etc/fonts.xml | cmp -s - $T/ss.new || F "replace+CJK: sans-serif family must stay stock: $(cat $T/ss.new)"
[ "$(grep -c "$REF" $O)" = 3 ] || F "replace+CJK: chosen font should appear in exactly the 3 language families"
awk '/<\/family>/ && !d { getline; print; d = 1 }' $O | grep -q 'lang="zh-Hans"' || F "replace+CJK: zh-Hans family must follow sans-serif"
for l in zh-Hans zh-Hant ja; do
    sed -n "/<family lang=\"$l\">/,/<\/family>/p" $O | grep -q "$REF" || F "replace+CJK: $l family not pointing at the chosen font"
done
grep -q 'CJK font' "$T/log" || F "replace+CJK: log line missing"
# 西文字体（OS/2 没有 CJK 位）照旧整体替换
SYSTEM_FONT=/data/media/0/Fonts/latin-os2.ttf; rm -f $SYS/sysfont.try
sysfont_prepare
sed -n '/name="sans-serif"/,/<\/family>/p' $W/sysfont/fonts.xml | sed -n 2p | grep -q "$REF" || F "replace+latin: sans-serif first font must be the chosen one"
rm -f "$VD/fonts/cjk.ttf" "$VD/fonts/latin-os2.ttf"
SYSTEM_FONT=/data/media/0/Fonts/NotoSansSymbols2-Regular.ttf
# 不认的方式值按补字
SYSTEM_FONT_MODE=bogus; rm -f $SYS/sysfont.try
sysfont_prepare
[ "$(cat $W/sysfont/mode 2>/dev/null)" = fallback ] || F "unknown mode must fall back to fallback"

# --- 1c. 保险：两次没开机完成 -> 第三次退回原样字体、记 sysfont.bad；两种方式都一样
for mode in fallback replace; do
    SYSTEM_FONT_MODE=$mode; rm -f $SYS/sysfont.try $SYS/sysfont.bad
    sysfont_prepare; sysfont_prepare      # 开机完成时 after_boot 会删 sysfont.try；这里不删 = 两次都没开完
    [ "$(sed -n 1p $SYS/sysfont.try)" = 2 ] || F "$mode: try counter should be 2"
    sysfont_prepare
    [ -d $W/sysfont ] && F "$mode: third try must use stock fonts"
    [ "$(cat $SYS/sysfont.bad 2>/dev/null)" = "$SYSTEM_FONT" ] || F "$mode: sysfont.bad not written"
    sysfont_prepare
    [ -d $W/sysfont ] && F "$mode: bad font must stay off until picked again"
done
grep -q 'rm -f \$SYS/sysfont.try' host/boot/lib/afterboot.sh || F "afterboot no longer clears sysfont.try on boot completed"
rm -f $SYS/sysfont.bad $SYS/sysfont.try
# 不在字体目录 / 坏字体 / 原样
for bad in /system/etc/hosts /data/media/0/Fonts/tiny.ttf /data/media/0/Fonts/notafont.ttf /data/media/0/Fonts/../x.ttf; do
    SYSTEM_FONT=$bad; sysfont_prepare
    [ -d $W/sysfont ] && F "must ignore $bad"
done
SYSTEM_FONT=; sysfont_prepare; [ -d $W/sysfont ] && F "empty SYSTEM_FONT must be stock"

# --- 2. 目录映射 + 候选列表
[ "$(sysfont_host /data/media/0/KindleUserFonts/a.ttf)" = /mnt/base-us/fonts/a.ttf ] || F "KindleUserFonts not mapped to /mnt/base-us/fonts"
[ "$(sysfont_host /sdcard/KindleUserFonts/a.ttf)" = /mnt/base-us/fonts/a.ttf ] || F "/sdcard/KindleUserFonts not mapped"
[ "$(sysfont_host /data/media/0/Fonts/a.ttf)" = "$VD/fonts/a.ttf" ] || F "Fonts mapping changed"
sysfont_host /data/media/0/KindleUserFonts/sub/a.ttf >/dev/null && F "subdirectory must be rejected"
sysfont_list
L=$X/ctl/fonts
[ -f $L ] || F "sysfont_list wrote nothing"
grep -qx "/data/media/0/Fonts/NotoSansSymbols2-Regular.ttf|20484" $L || F "list: symbols font missing: $(cat $L)"
grep -qx "/data/media/0/Fonts/京华 老宋体.otf|20484" $L || F "list: name with space / CJK missing"
grep -qE 'tiny|notafont|readme|bad' $L && F "list: bad / unsafe entries listed: $(cat $L)"
ls $X/ctl | grep -q 'fonts.tmp' && F "list: tmp file left"
# 再列一次：新放进来的好字体列上、坏的照样挡掉，已有的不重复；大小不用 wc -c（busybox 会读整个文件）
mkfont "$VD/fonts/later.ttf"; { printf 'XXXX'; head -c 30000 /dev/zero; } > "$VD/fonts/later-bad.ttf"
sysfont_list
grep -q 'later.ttf|20484' $L || F "list: new font not listed"
grep -q 'later-bad' $L && F "list: new bad font listed"
[ "$(grep -c NotoSansSymbols2 $L)" = 1 ] || F "list: entry lost or duplicated"
sed -n '/^sysfont_list()/,/^}/p' $CT | grep -v '^ *#' | grep -q 'wc -c' && F "sysfont_list must not use wc -c (reads whole files)"

# --- 3. 设置 / 命令通道
grep -q '^    SYSTEM_FONT_MODE=fallback ' $ST || F "settings: SYSTEM_FONT_MODE default must be fallback"
grep -q 'SYSTEM_FONT_MODE=fallback|SYSTEM_FONT_MODE=replace|SYSTEM_FONT_MODE=default) ;; SYSTEM_FONT_MODE=\*) continue ;;' $ST || F "settings_apply: SYSTEM_FONT_MODE whitelist"
# 两个键表（发布给面板的、settings_apply 接受的）里都要有；后面可以再有别的键（以前要求它排在最后，新键一加就误报）
[ "$(grep -c 'for k in KFB_CONTRAST .* SYSTEM_FONT_MODE\( \|;\)' $ST)" = 2 ] || F "SYSTEM_FONT_MODE must be both published and accepted"
grep -q 'SYSTEM_FONT_LIVE_MODE=' $ST || F "settings_publish: SYSTEM_FONT_LIVE_MODE"
grep -q 'SYSTEM_FONT_BAD=%s.*cat \$SYS/sysfont.bad' $ST || F "settings_publish: SYSTEM_FONT_BAD (panel shows the automatic fallback)"
grep -q "grep -q '^SYSTEM_FONT_MODE=' \"\$sfile.upd\" 2>/dev/null && rm -f \$SYS/sysfont.bad \$SYS/sysfont.try" $ST || F "mode change must clear the boot-failure record"
grep -q 'fontlist) type sysfont_list' host/boot/lib/cmd.sh || F "cmd.sh: no fontlist"
awk '/^container_start \|\|/ { c = NR } c && NR > c && /settings_publish/ { ok = 1; exit } END { exit !ok }' host/boot/veradroid.sh || F "veradroid.sh: SYSTEM_FONT_LIVE not re-published after container_start"
grep -q 'mkdir -p \$VD/fonts' $CT || F "container: veradroid-mini/fonts not created before bind"

# --- 4. MiniStub
JAVAC=javac; JAVA=java
for d in /opt/homebrew/opt/openjdk/bin /usr/local/opt/openjdk/bin; do [ -x $d/javac ] && { JAVAC=$d/javac; JAVA=$d/java; }; done
if "$JAVAC" -version >/dev/null 2>&1; then
    "$JAVAC" -encoding UTF-8 -nowarn -d $T/cls $S/SysFont.java $M/tests-jvm/com/veradroid/mini/SysFontTest.java 2>&1 | grep -v '^Note'
    "$JAVA" -Dfile.encoding=UTF-8 -cp $T/cls com.veradroid.mini.SysFontTest >/dev/null || F "SysFontTest"
else
    echo "sysfont: no JDK, JVM part skipped"
fi
grep -q '^import android\.' $S/SysFont.java && F "SysFont.java must stay plain Java"
P=$S/MiniPanelActivity.java
grep -q 'KfbBridge.sendCmd("fontlist")' $P || F "panel does not ask the host for the font list"
grep -q 'KfbBridge.applySetting("SYSTEM_FONT", ' $P || F "panel does not write SYSTEM_FONT"
grep -q 'KfbBridge.applySetting("SYSTEM_FONT_MODE", next)' $P || F "panel does not write SYSTEM_FONT_MODE"
grep -q 'moreContainer.addView(fontRow);' $P || F "font row not added to the panel"
grep -q 'path.equals(cur) && !(curBad' $P || F "picking the auto-reverted font again must retry"
grep -q 'resetIdleClose();   // 等列表时面板别自己关掉' $P || F "panel may idle-close while waiting for the font list"
[ "$(grep -c 'holdIdleWhile(new InkUi.Builder' $P)" -ge 3 ] || F "font dialogs must hold the panel idle close"
grep -q 'new File(CTL_DIR, "fonts")' $S/KfbBridge.java || F "KfbBridge does not read ctl/fonts"
grep -q 'android:versionCode="\(3[2-9]\|[4-9][0-9]\)"' $M/AndroidManifest.xml || F "MiniStub versionCode must be >= 32"
# 不打包字体（尤其 Kindle 自带的）
find android host installer builder -type f \( -iname '*.ttf' -o -iname '*.otf' -o -iname '*.ttc' \) 2>/dev/null | grep -q . && F "font files must not be packaged"

[ "$fail" = 0 ] && echo "sysfont_test OK"
exit $fail
