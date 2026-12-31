#!/bin/sh
# 从 Kindle 回来时命令监听交接期间做的手势不能丢（走查 0.4.121：老机型上回来后第一次下拉总是没反应）。
# action.sh 的 send：监听活着就直接发；正在交接（$W/cmd.handoff 是 5 秒内写的，或 $W/thawing 在）就等新监听起来、带新密钥再发；
# 记号是残留的（超过 5 秒）不拖住手势；没人监听又不在交接就不发。veradroid.sh start_helpers：旧监听一结束马上起新的。
# 功能部分要 /proc/uptime 和 mkfifo（build host / 设备上的 BusyBox）；Mac 上只做静态检查。
cd "$(dirname "$0")/.." || exit 2
fail=0
sh -n host/boot/action.sh || fail=1
sh -n host/boot/veradroid.sh || fail=1
# 静态：start_helpers 里结束旧监听之后紧接着起新监听，中间没有别的后台进程；留交接记号、拿住 FIFO
awk '/^start_helpers\(\) \{/{f=1} f&&/kill \$\(cat \$W\/cmd.pid/{k=NR} f&&/cmd_listen/&&!c{c=NR} f&&/watchdog &/&&!w{w=NR} f&&/^}/{exit} END{exit !(k && c && w && c > k && c < w && c - k <= 3)}' host/boot/veradroid.sh \
    || { echo "FAIL: start_helpers 没有在结束旧监听后马上起新监听"; fail=1; }
grep -q 'cmd.handoff' host/boot/veradroid.sh && grep -q 'exec 8<>\$X/ctl/cmd' host/boot/veradroid.sh && grep -q 'rm -f \$W/cmd.tok' host/boot/veradroid.sh \
    || { echo "FAIL: start_helpers 缺交接记号 / 拿住 FIFO / 作废旧密钥"; fail=1; }
[ "$(grep -c 'cmd_listen' host/boot/veradroid.sh)" = 1 ] || { echo "FAIL: veradroid.sh 里 cmd_listen 不是只起一次"; fail=1; }
if [ -r /proc/uptime ] && command -v mkfifo >/dev/null 2>&1; then
    T=$(mktemp -d); W=$T/w; X=$W/kfb; mkdir -p "$X/ctl"; mkfifo "$X/ctl/cmd"
    awk '/^send_now\(\) \{/{f=1} f{print} f&&/^send\(\) \{/{s=1} s&&/^}/{exit}' host/boot/action.sh > "$T/send.sh"
    ( exec 3<>"$X/ctl/cmd"; while read -r l <&3; do [ -n "$l" ] && echo "$l" >> "$T/got"; done ) & RD=$!
    sleep 30 & LIVE=$!
    run() { W="$W" X="$X" sh -c '. "$1"; send "$2"' sh "$T/send.sh" "$1"; }
    got() { cat "$T/got" 2>/dev/null | tr '\n' '|'; }
    now() { read -r u _ < /proc/uptime; echo "${u%%.*}"; }
    # 1. 监听活着、不在交接：马上发，带密钥
    echo "$LIVE" > "$W/cmd.pid"; echo TOK1 > "$W/cmd.tok"; : > "$T/got"
    run panel; sleep 1
    [ "$(got)" = "TOK1 panel|" ] || { echo "FAIL 1: 监听活着时没有马上发（$(got)）"; fail=1; }
    # 2. 正在交接（旧监听没了、旧密钥作废、记号是刚写的）：先不发；新监听写好 pid 和密钥、记号撤掉后带新密钥发出去
    echo 999999 > "$W/cmd.pid"; rm -f "$W/cmd.tok"; now > "$W/cmd.handoff"; : > "$T/got"
    run panel; sleep 1
    [ -z "$(got)" ] || { echo "FAIL 2: 交接还没完就发了（$(got)）"; fail=1; }
    echo "$LIVE" > "$W/cmd.pid"; echo TOK2 > "$W/cmd.tok"; rm -f "$W/cmd.handoff"; sleep 1
    [ "$(got)" = "TOK2 panel|" ] || { echo "FAIL 2: 新监听起来后命令没有带新密钥发出去（$(got)）"; fail=1; }
    # 3. 记号是残留的（30 秒前写的）、监听活着：不拖，马上发
    echo "$(( $(now) - 30 ))" > "$W/cmd.handoff"; : > "$T/got"
    run panel; sleep 1
    [ "$(got)" = "TOK2 panel|" ] || { echo "FAIL 3: 残留的交接记号拖住了手势（$(got)）"; fail=1; }
    rm -f "$W/cmd.handoff"
    # 4. 没人监听、也不在交接：不发，也不留等待的进程
    echo 999999 > "$W/cmd.pid"; : > "$T/got"
    run panel; sleep 1
    [ -z "$(got)" ] || { echo "FAIL 4: 没人监听时发了（$(got)）"; fail=1; }
    # 5. 解冻进行中（thawing 在）、3 秒内一直没有新监听：到点放弃，不发
    mkdir "$W/thawing"; : > "$T/got"
    run panel; sleep 4
    [ -z "$(got)" ] || { echo "FAIL 5: 等不到监听却发了（$(got)）"; fail=1; }
    kill $RD $LIVE 2>/dev/null; rm -rf "$T"
    echo "cmd_handoff_test: functional cases ran"
else
    echo "cmd_handoff_test: static checks only (no /proc/uptime here)"
fi
[ "$fail" = 0 ] && echo "cmd_handoff_test: PASS"
exit $fail
