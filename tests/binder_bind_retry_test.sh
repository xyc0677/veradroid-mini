#!/bin/sh
# 容器启动时把 /dev/vndbinder 绑到容器的 /dev/binder：一次不成要重试（最多 3 次），都不成要记下两头的现状
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
for C in host/boot/lib/container.sh host/pw6/boot/lib/container.sh host/k49/boot/lib/container.sh host/legacy/boot/lib/container.sh; do
    [ -f "$C" ] || continue
    T=$(mktemp -d); mkdir -p $T/r/dev
    # 只取重试那一段来跑：mount / usleep 用假的，第 N 次才成功
    sed -n '/_bd_i=0$/,/^        fi$/p' "$C" > $T/blk.sh
    [ -s $T/blk.sh ] || { bad "$C: retry block not found"; rm -rf $T; continue; }
    run() { OK_AT=$1 R=$T/r sh -c "n=0; binder_ok=; mount() { n=\$((n + 1)); [ \$n -ge \$OK_AT ]; }; usleep() { :; }; sleep() { :; }; . $T/blk.sh; echo \"ok=\${binder_ok:-0} tries=\$n\"" 2>$T/err; }
    [ "$(run 1)" = "ok=1 tries=1" ] && [ ! -s $T/err ] && ok "$C: first try works: no retry, nothing logged" || bad "$C: first try: $(run 1) $(cat $T/err)"
    [ "$(run 2)" = "ok=1 tries=2" ] && grep -q "bound on try 2" $T/err && ok "$C: second try works and is logged" || bad "$C: second try: $(run 2) $(cat $T/err)"
    [ "$(run 9)" = "ok=0 tries=3" ] && grep -q "failed 3 times: src=" $T/err && ok "$C: gives up after 3 tries and logs both ends" || bad "$C: give up: $(run 9) $(cat $T/err)"
    rm -rf $T
done
[ $fail = 0 ] && echo "binder-bind-retry-test: PASS" || { echo "binder-bind-retry-test: FAIL"; exit 1; }
