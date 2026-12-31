#!/bin/sh
# 诊断收集找微信读书：以前只认 com.tencent.weread.eink，装 com.tencent.weread.einl（改名版）或手机版 com.tencent.weread 的用户，
# 诊断里 android-weread-package.txt / android-gfx-weread.txt 是空的。现在按前缀从 packages.list 找（common.sh weread_pkgs）。
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
c=host/boot/lib/common.sh
sh -n $c || fail "syntax: $c"
sed -n '/^weread_pkgs() {/,/^}/p' $c > "$T/f.sh"
[ -s "$T/f.sh" ] || fail "weread_pkgs missing from common.sh"
mkdir -p "$T/sys/data/system"
printf 'com.veradroid.mini 10010 0 /data/user/0/com.veradroid.mini default 3003\ncom.tencent.weread.einl 10063 0 /data/user/0/com.tencent.weread.einl default none\ncom.tencent.weread 10064 0 /data/user/0/com.tencent.weread default none\ncom.tencent.wereadx.bad;rm 1 0 /x default none\n' > "$T/sys/data/system/packages.list"
r=$(SYS="$T/sys" sh -c '. "$1"; weread_pkgs' sh "$T/f.sh")
[ "$r" = "com.tencent.weread.einl com.tencent.weread" ] || fail "weread_pkgs gave '$r'"
rm -f "$T/sys/data/system/packages.list"
r=$(SYS="$T/sys" sh -c '. "$1"; weread_pkgs' sh "$T/f.sh")
[ "$r" = "com.tencent.weread.eink" ] || fail "no packages.list should fall back to .eink, got '$r'"
w=host/boot/lib/watchdog.sh
sh -n $w || fail "syntax: $w"
grep -q "dumpsys package com.tencent.weread.eink'" $w && fail "diag_save still dumps only com.tencent.weread.eink"
grep -q 'for dg_p in $dg_wr; do .*dumpsys package $dg_p' $w || fail "diag_save does not loop over weread_pkgs (package)"
grep -q 'for dg_p in $dg_wr; do .*dumpsys gfxinfo $dg_p' $w || fail "diag_save does not loop over weread_pkgs (gfxinfo)"
echo "weread_pkgs_test: ok"
