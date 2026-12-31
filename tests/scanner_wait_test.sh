#!/bin/sh
# 回 Kindle 后先等 Kindle 的扫描服务能应答再发重扫请求；等不到就照旧往下走
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
for F in host/boot/lib/framework.sh host/pw6/boot/lib/framework.sh host/k49/boot/lib/framework.sh host/legacy/boot/lib/framework.sh; do
    [ -f "$F" ] || continue
    T=$(mktemp -d); mkdir -p $T/bin
    # 假 lipc-probe：第 3 次调用起才列出属性（模拟 scanner 晚起来）
    cat > $T/bin/lipc-probe <<EOS
#!/bin/sh
n=\$(cat $T/n 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > $T/n
[ \$n -ge \${READY_AT:-3} ] && echo "reScanFile  w  Str"
exit 0
EOS
    chmod +x $T/bin/lipc-probe
    { echo "t() { echo \"\$*\" >> $T/log; }"; echo '_fw_tmo() { shift; "$@"; }'; echo "_fw_now_s() { c=\$(cat $T/clk 2>/dev/null || echo 0); c=\$((c + 3)); echo \$c > $T/clk; echo \$c; }"; echo 'sleep() { :; }'; sed -n '/^fw_scanner_wait() {/,/^}/p' "$F"; } > $T/f.sh
    PATH=$T/bin:$PATH READY_AT=3 sh -c ". $T/f.sh; fw_scanner_wait 90"; r=$?
    [ $r = 0 ] && [ "$(cat $T/n)" = 3 ] && grep -q "scanner answering" $T/log && ok "$F: waits until the scanner answers (3 probes)" || bad "$F: wait: rc=$r probes=$(cat $T/n) log=$(cat $T/log 2>/dev/null)"
    rm -f $T/n $T/clk $T/log
    PATH=$T/bin:$PATH READY_AT=9999 sh -c ". $T/f.sh; fw_scanner_wait 30"; r=$?
    [ $r = 1 ] && grep -q "still not answering" $T/log && ok "$F: gives up after the limit and carries on" || bad "$F: give up: rc=$r log=$(cat $T/log 2>/dev/null)"
    grep -q 'fw_scanner_wait 90; launcher_ensure; fw_tidy_crash' "$F" && ok "$F: the after-return job waits before rescanning" || bad "$F: not wired"
    rm -rf $T
done
[ $fail = 0 ] && echo "scanner-wait-test: PASS" || { echo "scanner-wait-test: FAIL"; exit 1; }
