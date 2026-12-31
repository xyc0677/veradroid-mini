#!/bin/sh
# 老底包 + 核心进程重启过 → 退出时提示重跑安装脚本；没重启过、七天内说过都不提示
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2; trap 'rm -rf "$T"' EXIT
for f in common.sh container.sh watchdog.sh; do sh -n host/boot/lib/$f || fail "$f syntax"; done; sh -n host/boot/stop.sh || fail "stop.sh syntax"
sed -n '/^base_old_notice()/,/^}/p' host/boot/lib/common.sh > $T/f.sh; [ -s $T/f.sh ] || fail "function missing"
run() { ( W=$T/w; VD_START_LOG=$T/vd/logs/start.log; vd_notice() { echo "$VN_TAG $1" >> $T/said; }; . $T/f.sh; base_old_notice; wait ); }
said() { [ -f $T/said ] && grep -c . $T/said || echo 0; }
mkdir -p $T/w $T/vd
: > $T/w/base.old; run; [ "$(said)" = 0 ] || fail "said without a restart"; [ ! -f $T/w/base.old ] || fail "flag left"
: > $T/w/base.old; : > $T/w/base.old.ssr; run; [ "$(said)" = 1 ] || fail "not said"; grep -q '^TIP ' $T/said || fail "logged as not started"
[ ! -f $T/w/base.old.ssr ] || fail "restart flag left"
: > $T/w/base.old.ssr; run; [ "$(said)" = 1 ] || fail "said twice within 7 days"
echo $(($(date +%s) - 700000)) > $T/vd/state/base-notice; : > $T/w/base.old.ssr; run; [ "$(said)" = 2 ] || fail "not said again after 7 days"
echo junk > $T/vd/state/base-notice; : > $T/w/base.old.ssr; run; [ "$(said)" = 3 ] || fail "bad stamp blocks it"
n=$(grep -n 'base_old_notice$' host/boot/stop.sh | cut -d: -f1); m=$(grep -n 'stop.clean.tmp' host/boot/stop.sh | head -1 | cut -d: -f1); [ "$n" -lt "$m" ] || fail "runs after stop.clean"
echo "PASS base_old_notice"
