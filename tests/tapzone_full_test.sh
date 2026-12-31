#!/bin/sh
# 点屏翻页“全屏”档（R55，反馈 #442）：面板“更多设置”的 TAPZONE 多一档 100 = 点哪里都下一页、只有左边 15% 上一页。
# settings.sh 认 TAPZONE=100（以前会被当成坏值丢掉），gestures_write 写成 veradroid-input 的 G_TZFULL_APPS；
# 面板按钮能切到这一档；推荐设置认 100。诊断包带上 veradroid-input 的点按记录 input-taps.txt（S19，#440）。
# 触摸本身的行为在完整版 tests/vinput/run.py tapzone_cases / taplog_cases（Linux）。
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
S=host/boot/lib/settings.sh
sh -n $S || fail "syntax"
grep -q 'TAPZONE=0|TAPZONE=25|TAPZONE=33|TAPZONE=100|TAPZONE=default)' $S || fail "settings.sh does not accept TAPZONE=100"
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
fn=$(sed -n '/^gestures_write() {/,/^}/p' $S)
for v in 0 25 33 100; do
    out=$(W=$T SYS=$T/sys TAPZONE=$v sh -c '
        single_app_active() { return 1; }; rot_deg() { echo 0; }
        eval "$1"; gestures_write; grep "^G_TZ" $W/gestures | tr "\n" " "' sh "$fn")
    tz="-,com.tencent.weread.eink,com.tencent.weread"
    case $v in
        0) want="G_TZ25_APPS=none G_TZ33_APPS=none G_TZFULL_APPS=none " ;;
        25) want="G_TZ25_APPS=$tz G_TZ33_APPS=none G_TZFULL_APPS=none " ;;
        33) want="G_TZ25_APPS=none G_TZ33_APPS=$tz G_TZFULL_APPS=none " ;;
        100) want="G_TZ25_APPS=none G_TZ33_APPS=none G_TZFULL_APPS=$tz " ;;
    esac
    case "$out" in "$want"*) ;; *) fail "TAPZONE=$v: $out" ;; esac
done
P=android/MiniStub/src/com/veradroid/mini
grep -q 'TAPZONE_STEPS = {0, 25, 33, 100}' $P/MiniPanelActivity.java || fail "panel button does not reach 100"
grep -q '{ "TAPZONE", "0|25|33|100" }' $P/AppReco.java || fail "AppReco does not accept 100"
grep -q 'cp $W/input-taps.txt $d/input-taps.txt' host/boot/lib/watchdog.sh || fail "diag_save: no input-taps.txt"
grep -q 'input-taps.txt' host/boot/lib/mini-diag.sh || fail "mini-diag: no input-taps.txt"
grep -q '^STALE_KEEP=.* input-taps.txt ' host/boot/lib/container.sh || fail "STALE_KEEP: input-taps.txt"
if grep -q 'G_TZFULL_APPS' host/bin/veradroid-input 2>/dev/null; then :; else fail "host/bin/veradroid-input does not know G_TZFULL_APPS"; fi
echo "tapzone_full_test: ok"
