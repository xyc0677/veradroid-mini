#!/bin/sh
# 域名解析丢包后等 2 秒重试（默认 5 秒）：往 init.kindle.rc 加一次 RES_OPTIONS，不重复加、不动别的内容
cd "$(dirname "$0")/.." || exit 1
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT; fail=0; ok() { echo "ok: $1"; }; bad() { echo "FAIL: $1"; fail=1; }
L="host/pw6 host/k49 host/legacy"; [ -d host/boot/lib ] && L=host
for v in $L; do
    { grep -E "^RV_[BE]=" $v/boot/lib/bootwatch.sh; sed -n '/^resolv_opt_setup() {/,/^}/p' $v/boot/lib/bootwatch.sh; } > $D/fn.sh
    R=$D; t() { :; }; . $D/fn.sh; printf 'on early-init\n    export LD_PRELOAD /x\n' > $D/init.kindle.rc; cp $D/init.kindle.rc $D/o
    resolv_opt_setup; resolv_opt_setup
    [ "$(grep -c 'export RES_OPTIONS "timeout:2 attempts:3"' $D/init.kindle.rc)" = 1 ] && ok "$v 加了一次" || bad "$v 次数不对"
    head -2 $D/init.kindle.rc | cmp -s - $D/o && ok "$v 原内容不变" || bad "$v 原内容变了"
    [ "$(sed -n '/export RES_OPTIONS/{x;p;d};x' $D/init.kindle.rc)" = "on early-init" ] && ok "$v 在 early-init 里" || bad "$v 位置不对"
    grep -q '^resolv_opt_setup$' $v/boot/veradroid.sh && ok "$v 开机时会调" || bad "$v 没接上"
done
exit $fail
