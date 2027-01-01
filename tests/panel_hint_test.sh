#!/bin/sh
# #843：完整面板已经开着时再下拉一次，不再弹“面板”牌子；没开、记号是别的界面留的、记号文件不在时照弹。命令每次都发。
# 面板开着的记号：MiniStub 的 TapZones 把盖着屏幕的界面名写进 /dev/kfb/home/tzoff（面板 = panel，书架 = page）。
cd "$(dirname "$0")/.." || exit 2
fail=0; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; X=$T/kfb; SYS=$T/sys; mkdir -p "$X/home" "$SYS"
awk '/^run_action\(\) \{/{f=1} f{print} f&&/^}/{exit}' host/boot/action.sh > "$T/ra.sh"; [ -s "$T/ra.sh" ] || { echo "FAIL: no run_action"; exit 1; }
run() {   # run <tzoff 内容，- = 没有文件> <NATIVE_PANEL>
    : > "$T/out"; rm -f "$X/home/tzoff"; [ "$1" = - ] || printf '%s' "$1" > "$X/home/tzoff"
    X=$X SYS=$SYS T=$T NATIVE_PANEL=$2 sh -c 'send() { echo "send $1" >> "$T/out"; }; hint() { echo "hint $1" >> "$T/out"; }; . "$T/ra.sh"; run_action panel; wait'
    sort "$T/out" | tr '\n' '|'
}
eq() { [ "$2" = "$3" ] || { echo "FAIL: $1: got [$2] want [$3]"; fail=1; }; }
eq "面板没开、没有记号" "$(run - 0)" "hint panel|send panel|"
eq "在书架上（记号只有 page）" "$(run '[page]' 0)" "hint panel|send panel|"
eq "面板开着" "$(run '[panel]' 0)" "send panel|"
eq "书架上打开的面板" "$(run '[page, panel]' 0)" "send panel|"
eq "旧版面板应用写的记号（只有 1）" "$(run '1
' 0)" "hint panel|send panel|"
eq "极速面板自己有反馈" "$(run - 1)" "send panel|"
grep -q 'OWNERS.toString().getBytes()' android/MiniStub/src/com/veradroid/mini/TapZones.java || { echo "FAIL: TapZones 没把界面名写进记号"; fail=1; }
grep -q 'TapZones.cover("panel", true)' android/MiniStub/src/com/veradroid/mini/MiniPanelActivity.java || { echo "FAIL: 面板打开时没放记号"; fail=1; }
# #844：进阅读页时小窗没起来就补起
grep -q 'if (r == ReaderPage.READER) StatusOverlayService.ensure(app);' android/MiniStub/src/com/veradroid/mini/ReaderWatch.java || { echo "FAIL: 进阅读页时没有补起时间电量"; fail=1; }
[ $fail = 0 ] && echo "=== panel_hint_test: PASS ===" || { echo "=== panel_hint_test: FAIL ==="; exit 1; }
