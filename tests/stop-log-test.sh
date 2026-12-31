#!/bin/sh
# 停止脚本的输出被调用方丢到 /dev/null 时，改写到 /tmp 的停止日志（诊断包带它），别的去向不动
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
for S in ${STOP_FILES:-host/boot/stop.sh}; do
    h=mini
    n1=$(grep -n '^\. "\$VD/boot/lib/common.sh"$' $S | cut -d: -f1); n2=$(grep -n '^    exec >>\$_sl 2>&1$' $S | cut -d: -f1)
    [ -n "$n1" ] && [ -n "$n2" ] && [ "$n2" -lt "$n1" ] && [ "$n2" -gt $((n1 - 6)) ] && ok "$h: redirect sits just before common.sh is loaded (vx_mark must stay right after common.sh)" || bad "$h: no redirect block"
    grep -q '^_sl=/tmp/veradroid\(-mini\)\{0,1\}-stop.log$' $S && ok "$h: writes to the stop log in /tmp" || bad "$h: wrong log file"
    # 行为：把这一段抽出来跑（日志文件换成临时文件）。Linux 才有 /proc/$$/fd，本机没有就只做上面的静态检查
    if [ -e /proc/$$/fd/1 ]; then
        T=$(mktemp -d)
        { sed -n '/^_sl=\/tmp\/veradroid/,/^fi$/p' $S | sed "s|^_sl=.*|_sl=$T/stop.log|"; echo 'echo "line from stop"'; } > $T/s.sh
        sh $T/s.sh > /dev/null 2>&1; grep -q "line from stop" $T/stop.log 2>/dev/null && ok "$h: output sent to /dev/null lands in the stop log" || bad "$h: not captured"
        o=$(sh $T/s.sh 2>&1); [ "$o" = "line from stop" ] && ok "$h: output going elsewhere is left alone" || bad "$h: redirected although not /dev/null"
        head -c 300000 /dev/zero | tr '\0' 'x' > $T/stop.log; sh $T/s.sh > /dev/null 2>&1; [ "$(wc -c < $T/stop.log)" -lt 70000 ] && ok "$h: a big log is trimmed first" || bad "$h: not trimmed ($(wc -c < $T/stop.log))"
        rm -rf $T
    fi
    sh -n $S || bad "$h: syntax"
done
[ $fail = 0 ] && echo "stop-log-test: PASS" || { echo "stop-log-test: FAIL"; exit 1; }
