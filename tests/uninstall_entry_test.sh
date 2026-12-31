#!/bin/sh
# #406（KO2）：面板“卸载 Mini…”和“检查更新”挨着、样子一样，容易误点。离线检查：
#  1. 卸载入口是“更多设置”里最后加进去的一行，离上面一排按钮 >= 24dp，靠右、灰色、小字、不是方框按钮；
#  2. “检查更新”那一排里没有卸载；
#  3. 确认框用 InkUi.destructive()：右边实心主按钮是“取消”并拿默认焦点，卸载在左边、白底灰字；
#  4. 原生面板 vdminipanel 没有卸载入口（有了要一起改）。
# 用法：sh tests/uninstall_entry_test.sh   全过返回 0
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
SRC="$REPO_DIR/android/MiniStub/src/com/veradroid/mini"
P="$SRC/MiniPanelActivity.java"; U="$SRC/MiniUninstall.java"; I="$SRC/InkUi.java"
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  [PASS] $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  [FAIL] $1" >&2; }
chk() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

echo "--- 面板入口 ---"
last_add=$(grep -n 'moreContainer.addView(' "$P" | tail -1 | cut -d: -f2-)
chk "更多设置最后一行是卸载" 'echo "$last_add" | grep -q "moreContainer.addView(uninstallRow)"'
chk "卸载不再用 makeFlexButton" '! grep -q "makeFlexButton(\"卸载" "$P"'
gap=$(sed -n 's/.*UNINSTALL_GAP_DP = \([0-9]*\);.*/\1/p' "$P")
# #419：拉开但别太高：间距 12–20dp，上下内边距 <= 4dp、不留字体内边距（以前 36dp + 6/4，比原来的方框按钮还高，面板底下空一大块）
chk "和上面按钮拉开 12–20dp（现在 ${gap}dp）" '[ -n "$gap" ] && [ "$gap" -ge 12 ] && [ "$gap" -le 20 ]'
pad=$(sed -n 's/.*UNINSTALL_PAD_DP = \([0-9]*\);.*/\1/p' "$P")
chk "卸载行上下内边距 <= 4dp（现在 ${pad}dp）" '[ -n "$pad" ] && [ "$pad" -le 4 ]'
chk "卸载行用 UNINSTALL_GAP_DP 做上边距" 'grep -q "makeRow(dp(UNINSTALL_GAP_DP))" "$P"'
blk=$(sed -n '/More Row D/,/moreContainer.addView(uninstallRow)/p' "$P")
chk "卸载字不留字体内边距、上下用 UNINSTALL_PAD_DP" 'echo "$blk" | grep -q "setIncludeFontPadding(false)" && echo "$blk" | grep -q "dp(UNINSTALL_PAD_DP), dp(4), dp(UNINSTALL_PAD_DP))"'
chk "灰色字" 'echo "$blk" | grep -q "setTextColor(UNINSTALL_GRAY)" && grep -q "UNINSTALL_GRAY = 0xFF808080" "$P"'
chk "小字（<= 12sp）、不加粗、靠右" 'echo "$blk" | grep -q "COMPLEX_UNIT_SP, 12)" && echo "$blk" | grep -q "Typeface.DEFAULT)" && echo "$blk" | grep -q "Gravity.RIGHT"'
chk "没有方框背景" '! echo "$blk" | grep -q "setBackground"'
chk "点了还是走 MiniUninstall.show（两步确认）" 'echo "$blk" | grep -q "MiniUninstall.show("'
diagrow=$(sed -n '/More Row C/,/moreContainer.addView(diagRow)/p' "$P")
chk "检查更新那一排没有卸载" 'echo "$diagrow" | grep -q "检查更新" && ! echo "$diagrow" | grep -q "卸载"'

# #418：重启 Mini 在“上传日志 / 检查更新 / 清理缓存”同一排（不另起一行），点了先确认、再发宿主命令 restart
chk "重启 Mini 和检查更新同一排" 'echo "$diagrow" | grep -q "makeFlexButton(\"重启 Mini\", diagRow"'
rs=$(sed -n '/private void confirmRestartMini/,/^    }/p' "$P")
chk "重启先确认（取消 / 重启）、确认后才发 restart" 'echo "$rs" | grep -q "negative(\"取消\"" && echo "$rs" | grep -q "positive(\"重启\"" && echo "$rs" | grep -q "sendCmd(\"restart\")"'
chk "宿主命令监听认 restart（do_restart）" 'grep -q "restart) do_restart ;;" "$REPO_DIR/host/boot/lib/cmd.sh" && grep -q "^do_restart()" "$REPO_DIR/host/boot/lib/watchdog.sh"'

# #419：“更多设置”展开后一屏放不下时，下面几行（上传日志 / 重启 / 卸载）要滑得到：卡片在 ScrollView 里；刷新区域只报屏幕上看得见的部分
chk "面板卡片放在 ScrollView 里" 'grep -q "ScrollView scroller = new \(Guard\)\{0,1\}ScrollView(this)" "$P" && grep -q "backdrop.addView(scroller, cardLp)" "$P" && ! grep -q "backdrop.addView(card, cardLp)" "$P"'
chk "panelclean 的区域按屏幕高度截断" 'sed -n "/private String currentRect/,/^    }/p" "$P" | grep -q "heightPixels"'

echo "--- 确认框 ---"
conf=$(sed -n '/private static void confirm/,/^    }/p' "$U")
chk "确认框用 destructive()" 'echo "$conf" | grep -q "\.destructive()"'
chk "确认框有 取消" 'echo "$conf" | grep -q "negative(\"取消\""'
dbl=$(sed -n '/if (destructive && negative != null && positive != null)/,/} else {/p' "$I")
chk "destructive：先加卸载（左），后加取消（右）" '[ "$(echo "$dbl" | grep -n "row.addView(danger" | cut -d: -f1)" -lt "$(echo "$dbl" | grep -n "row.addView(cancel" | cut -d: -f1)" ]'
chk "destructive：取消是实心主按钮" 'echo "$dbl" | grep -q "button(a, negative, true"'
chk "destructive：卸载是白底灰字" 'echo "$dbl" | grep -q "button(a, positive, false" && echo "$dbl" | grep -q "setTextColor(WEAK_GRAY)"'
chk "destructive：取消拿默认焦点" 'echo "$dbl" | grep -q "defaultFocus = cancel" && grep -q "defaultFocus.requestFocus()" "$I"'
chk "普通对话框（非 destructive）不受影响：positive 仍是右边实心" 'sed -n "/} else {/,/root.addView(row, rp)/p" "$I" | grep -q "button(a, positive, true"'

echo "--- 原生面板 ---"
chk "vdminipanel 没有卸载入口" '! grep -q "卸载\|uninstall" "$REPO_DIR/tools/minipanel/vdminipanel.c"'

echo "uninstall_entry_test: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
