#!/bin/sh
# 编成位置无关代码（完整版 R63 / #469 移植），不需要设备：
#  1 compile_flags：编译期间加 --no-watch-dog 和 --compile-pic，已有的不重复、没有前导空格；COMPILE_PIC=0 不加 --compile-pic
#  2 odex_key 从 OAT 头读 has-patch-info / pic / compiler-filter；compile_reloc_why 对 NeedsRelocation 说明原因，别的状态不说
#  3 compile_one 用 compile_flags 设 dex2oat-flags
# 用法：sh tests/compile_pic_test.sh   全过返回 0
cd "$(dirname "$0")/.." || exit 2
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
fn() { awk -v n="$2" '$0 ~ "^" n "\\(\\) \\{" { p = 1 } p { print } p && /^}/ { exit }' "$1"; }
C=host/boot/lib/compile.sh
sh -n $C || fail "syntax $C"
grep -q 'nflags=$(compile_flags "$oflags")' $C || fail "3: compile_one does not use compile_flags"
for f in odex_key compile_flags compile_reloc_why; do eval "$(fn $C $f)"; done
grep -q '^odex_filter() { odex_key "$1" compiler-filter; }' $C || fail "2: odex_filter is not odex_key compiler-filter"
odex_filter() { odex_key "$1" compiler-filter; }

[ "$(compile_flags '')" = "--no-watch-dog --compile-pic" ] || fail "1: empty -> '$(compile_flags '')'"
[ "$(compile_flags '--foo')" = "--foo --no-watch-dog --compile-pic" ] || fail "1: --foo"
[ "$(compile_flags '--compile-pic --no-watch-dog')" = "--compile-pic --no-watch-dog" ] || fail "1: duplicated"
[ "$(COMPILE_PIC=0 compile_flags '')" = "--no-watch-dog" ] || fail "1: COMPILE_PIC=0"

SYS=$T/sys; P=com.tencent.weread.eink
app_dir() { echo "$P-1"; }
o=$SYS/data/app/$P-1/oat/arm; mkdir -p $o
printf 'xx\0compiler-filter\0speed\0has-patch-info\0false\0pic\0false\0' > $o/base.odex
[ "$(odex_filter $P)" = speed ] || fail "2: odex_filter '$(odex_filter $P)'"
[ "$(odex_key $P has-patch-info)" = false ] && [ "$(odex_key $P pic)" = false ] || fail "2: odex_key"
case "$(compile_reloc_why $P NeedsRelocation)" in *"no patch information (has-patch-info=false, pic=false)"*) ;; *) fail "2: why '$(compile_reloc_why $P NeedsRelocation)'" ;; esac
[ -z "$(compile_reloc_why $P BootImageOutOfDate)" ] || fail "2: reason for another status"
echo "compile-pic: ok"
