#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# #734：面板里选 Wi-Fi 网络。用假的 lipc 跑宿主的搜索 / 连接 / 密码错 / 退回原网络，再核对面板这边密码不走命令通道
set -u
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
pass() { echo "PASS: $*"; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/x/ctl" "$T/w"
export FW=$T
printf 'Home\t12345678\nOffice\t12345678\n' > "$T/prof"; echo Home > "$T/cur"
cat > "$T/bin/lipc-hash-prop" <<'E'
#!/bin/sh
case "$*" in
*profileData*) awk -F '\t' '{printf "Hash Index: [%d]\n\tnetid = (%d)\n\tessid = \"%s\"\n\tpsk = \"SECRET-%s\"\n", NR-1, NR, $1, $2}' "$FW/prof" ;;
*currentEssid*) c=$(cat "$FW/cur"); if [ -n "$c" ]; then printf '\tessid = "%s"\n\tconnected = "yes"\n' "$c"; else printf '\tconnected = "no"\n'; fi ;;
*scanList*) for l in "Home yes 5" "Office yes 3" "Cafe yes 4" "Free no 2"; do set -- $l; k=no; grep -q "^$1	" "$FW/prof" && k=yes
    printf 'Hash Index: [0]\n\tessid = "%s"\n\tknown = "%s"\n\tsecured = "%s"\n\tsignal = (%s)\n\tkey_mgmt = "WPA2"\n' "$1" $k $2 $3; done ;;
*createProfile*) l=$(cat); e=$(echo "$l" | sed -n 's/.*essid = "\([^"]*\)".*/\1/p'); p=$(echo "$l" | sed -n 's/.*psk = "\([^"]*\)".*/\1/p'); printf '%s\t%s\n' "$e" "$p" >> "$FW/prof" ;;
esac
E
cat > "$T/bin/lipc-get-prop" <<'E'
#!/bin/sh
case "$*" in *scanState*) echo idle ;; *cmState*) [ -s "$FW/cur" ] && echo CONNECTED || echo NA ;; *) echo 1 ;; esac
E
cat > "$T/bin/lipc-set-prop" <<'E'
#!/bin/sh
for v; do :; done
case "$*" in
*cmConnect*) p=$(awk -F '\t' -v w="$v" '$1 == w { print $2 }' "$FW/prof")
    case "$v:$p" in Cafe:goodpass1|HiddenNet:goodpass1|Home:*|Office:*|Free:*) printf '%s' "$v" > "$FW/cur" ;; *) : > "$FW/cur" ;; esac ;;
*deleteProfile*) awk -v n="$v" 'NR != n' "$FW/prof" > "$FW/prof.n"; mv "$FW/prof.n" "$FW/prof" ;;
esac
E
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
# macOS 没有 GNU stat -c：密码文件刚写的，时间按现在算
printf '#!/bin/sh\ncase "$1 $2" in "-c %%Y") date +%%s ;; esac\n' > "$T/bin/stat"
chmod 755 "$T/bin/"*
sed -n '/^wifi_saved() {/,/^wifi_connect() {/p' host/boot/lib/cmd.sh | sed '$d' > "$T/fn.sh"
sed -n '/^wifi_connect() {/,/^}/p' host/boot/lib/cmd.sh >> "$T/fn.sh"
grep -q '^wifi_psk_put() {' "$T/fn.sh" || fail "cmd.sh 里的 Wi-Fi 函数没取到"
cat > "$T/run.sh" <<'E'
PATH=$FW/bin:$PATH; X=$FW/x; W=$FW/w; SYS=$FW
t() { echo "$*" >> $FW/log; }; status_write() { :; }; wifi_state() { echo 1; }; wifi_set() { :; }; net_host_up() { return 0; }
. $FW/fn.sh
"$@"
E
# dash 的 printf 不认 \x（设备上的 BusyBox 认）：有 bash 就用 bash
SHX=$(command -v bash || echo sh)
run() { "$SHX" "$T/run.sh" "$@" 2>/dev/null; }
hx() { printf '%s' "$1" | od -An -tx1 | tr -d ' \n'; }
res() { sed -n "s/^$1=//p" "$T/x/ctl/wifi.result"; }

run wifi_list; [ "$(head -1 "$T/x/ctl/wifi.list")" = "*Home" ] || fail "正在用的网络没标出来"
grep -q SECRET "$T/x/ctl/wifi.list" && fail "列表里带出了密码"
run wifi_scan; [ "$(wc -l < "$T/x/ctl/wifi.scan" | tr -d ' ')" = 4 ] || fail "搜索结果条数不对"
grep -q "$(printf 'n\ty\t4\tWPA2\tCafe')" "$T/x/ctl/wifi.scan" || fail "搜索结果格式不对"
pass "列表、搜索"
run wifi_connect "$(hx Office)"; [ "$(res ok)" = 1 ] && [ "$(cat "$T/cur")" = Office ] || fail "切到已保存的网络失败"
run wifi_connect "$(hx Cafe)"; [ "$(res error)" = needpsk ] || fail "没给密码应该回 needpsk"
run wifi_psk_put "$(hx Cafe)" "$(hx wrongpass)" | grep -q ok=1 || fail "密码没收下"
run wifi_connect "$(hx Cafe)"; [ "$(res ok)" = 0 ] || fail "密码错却说连上了"
[ "$(cat "$T/cur")" = Office ] && [ -n "$(res restored)" ] || fail "密码错以后没退回原来的网络"
grep -q '^Cafe' "$T/prof" && fail "密码错的网络不该留在 Kindle 里"
run wifi_psk_put "$(hx Cafe)" "$(hx goodpass1)" >/dev/null
run wifi_connect "$(hx Cafe)"; [ "$(res ok)" = 1 ] && [ "$(cat "$T/cur")" = Cafe ] || fail "新网络没连上"
[ ! -e "$T/w/wifi.psk" ] || fail "密码文件用完没删"
run wifi_connect "$(hx Free)"; [ "$(res ok)" = 1 ] || fail "不加密的网络没连上"
grep -qE 'goodpass1|wrongpass' "$T/log" "$T/x/ctl/"* && fail "日志或结果里有密码"
pass "切换、要密码、密码错退回、新网络、不加密"

# 路由器改过密码：已保存的旧密码不对，输入新密码要真的换上（以前新密码被丢掉）
printf 'Home\t12345678\nOffice\t12345678\nCafe\twrongpass\n' > "$T/prof"; echo Home > "$T/cur"
run wifi_connect "$(hx Cafe)"; [ "$(res ok)" = 0 ] && grep -q '^Cafe' "$T/prof" || fail "没带密码时不该动已保存的网络"
run wifi_psk_put "$(hx Cafe)" "$(hx goodpass1)" >/dev/null
run wifi_connect "$(hx Cafe)"; [ "$(res ok)" = 1 ] && [ "$(cat "$T/cur")" = Cafe ] || fail "换过密码的网络输入新密码没连上"
[ "$(grep -c '^Cafe' "$T/prof")" = 1 ] && [ "$(wc -l < "$T/prof" | tr -d ' ')" = 3 ] || fail "旧配置没换掉，或者动了别的网络"
# 隐藏网络：不在搜索结果里，第一次带密码连上，切走以后不带、带密码都能再连
run wifi_psk_put "$(hx HiddenNet)" "$(hx goodpass1)" >/dev/null
run wifi_connect "$(hx HiddenNet)"; [ "$(res ok)" = 1 ] || fail "隐藏网络第一次没连上"
run wifi_connect "$(hx Home)"; run wifi_connect "$(hx HiddenNet)"; [ "$(res ok)" = 1 ] || fail "隐藏网络切走以后连不回去：$(res error)"
run wifi_connect "$(hx Home)"; run wifi_psk_put "$(hx HiddenNet)" "$(hx goodpass1)" >/dev/null
run wifi_connect "$(hx HiddenNet)"; [ "$(res ok)" = 1 ] || fail "隐藏网络带密码再连失败"
# 普通网络走远了：照旧马上说找不到，不断开现在的网络
printf 'Away\t12345678\n' >> "$T/prof"; run wifi_connect "$(hx Away)"; [ "$(res error)" = notfound ] && [ "$(cat "$T/cur")" = HiddenNet ] || fail "不在附近的网络没有直接说找不到"
pass "换过密码、隐藏网络、不在附近"

J=android/MiniStub/src/com/veradroid/mini
grep -q 'HostReq.send(a, "wifipsk "' $J/MiniWifi.java || fail "密码要走 HostReq"
grep 'sendCmd(' $J/MiniWifi.java | grep -qiE 'psk|pw' && fail "密码不能走命令通道"
grep -q 'openWifiPicker' $J/MiniPanelActivity.java || fail "面板没有入口"
grep -q 'wifipsk)' host/boot/lib/webadmin.sh || fail "宿主不认 wifipsk"
pass "面板入口、密码通道"
