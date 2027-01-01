#!/bin/sh
# 亮屏时后台重开 Wi-Fi 要几秒，这中间又锁屏（连按电源键）：最后 Wi-Fi 必须是关的，不然整段休眠都开着耗电（PW6 模拟器 12-31）
#  A 开的过程中又锁屏并冻结：开好以后再关掉，记号留着（醒来照常重开）  B 没有再锁屏：开着，记号清掉  C 还没开始开就又锁屏：不开
cd "$(dirname "$0")/.." || exit 2
fail=0; T=$(mktemp -d) || exit 2; trap 'rm -rf "$T"' EXIT
for S in ${SLEEP_FILES:-host/pw6/boot/lib/sleep.sh host/k49/boot/lib/sleep.sh host/legacy/boot/lib/sleep.sh host/boot/lib/sleep.sh}; do
    [ -f "$S" ] || continue
    sed -n '/^sleep_wifi_[a-z]*() {/,/^}/p; /^sleep_wifi_def()/p' "$S" > "$T/f.sh"
    for c in A B C; do
        rm -rf "$T/w"; mkdir -p "$T/w" "$T/sys"; echo SLEEP_WIFI_OFF=1 > "$T/sys/settings.conf"; echo 0 > "$T/wifi"; touch "$T/w/wifi.sleepoff"; echo active > "$T/w/sleep.cur"
        [ $c = C ] && { echo saver > "$T/w/sleep.cur"; touch "$T/w/saver_frozen"; }
        ( W=$T/w SYS=$T/sys SLEEP_WIFI_OFF=1; . "$T/f.sh"
          t() { :; }; tl() { :; }; sleep() { :; }; vd_timeout() { :; }; bat_charging() { return 1; }; status_write() { :; }; net_heal_kick() { :; }
          fis() { [ "$(cat "$1" 2>/dev/null)" = "$2" ]; }; wifi_state() { cat "$T/wifi"; }
          wifi_set() { echo "$1" > "$T/wifi"; [ "$1$c" = 1A ] && { echo saver > "$W/sleep.cur"; touch "$W/saver_frozen"; }; return 0; }
          sleep_wifi_restore; wait )
        r="$(cat "$T/wifi") $([ -f "$T/w/wifi.sleepoff" ] && echo mark)"
        case $c in A|C) want="0 mark" ;; B) want="1 " ;; esac
        [ "$r" = "$want" ] || { echo "FAIL $S ($c): wifi/mark = [$r], want [$want]"; fail=1; }
    done
done
[ $fail = 0 ] && echo "sleep-wifi-relock-test: PASS"; exit $fail
