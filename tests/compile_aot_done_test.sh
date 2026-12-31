#!/bin/sh
# 云端预编译已经装好的不再排队（完整版 b71dcb20 移植），不需要设备：
#  1 odex 过滤器 speed-profile / space 且 base.art 不空、或 speed / everything：compile_needed 不排（不锁屏、不 force-stop 微信读书）
#  2 base.art 空 / 没有、过滤器 interpret-only：照旧排
#  3 stale / force、APP_AOT_CLOUD=0、$W/compile.nocode.<包>、安装目录不是 -1 / -2：照旧排
#  4 compile_aot_done 和 aot_fetch_pkg（slim.sh）开头的快速跳过是同一个判断（两边对同一组情况答案一致）
# 用法：sh tests/compile_aot_done_test.sh   全过返回 0
cd "$(dirname "$0")/.." || exit 2
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
fn() { awk -v n="$2" '$0 ~ "^" n "\\(\\) \\{" { p = 1 } p { print } p && /^}/ { exit }' "$1"; }
C=host/boot/lib/compile.sh; S=host/boot/lib/slim.sh
sh -n $C || fail "syntax $C"; sh -n $S || fail "syntax $S"
grep -q '\[ "\$2" = stale \] || ! compile_aot_done "\$1" || return 1' $C || fail "compile_needed does not consult compile_aot_done"
for f in odex_key odex_filter compile_mode compile_done_filter compile_aot_done compile_needed; do eval "$(fn $C $f)"; done
eval "$(fn $S aot_fetch_pkg)"
SYS=$T/sys; W=$T/w; CLOG=$T/clog; R=$T/r; mkdir -p $W $R/system/framework/arm; : > $CLOG; : > $R/system/framework/arm/boot.art
P=com.tencent.weread.eink; DIR=$P-1
t() { :; }
app_dir() { [ -d "$SYS/data/app/$DIR" ] && echo "$DIR"; }
compile_pkg_mode() { echo "$2"; }
slim_sha() { echo NOSHA; }; sha256sum() { :; }; curl() { return 1; }   # aot_fetch_pkg 过了快速跳过就当取不到
setp() { # dir filter art(empty|x|none)
    DIR=$P-$1; rm -rf $SYS; o=$SYS/data/app/$DIR/oat/arm; mkdir -p $o; : > $SYS/data/app/$DIR/base.apk
    printf 'xx\0compiler-filter\0%s\0dex2oat-cmdline\0y\0' "$2" > $o/base.odex
    case "$3" in empty) : > $o/base.art ;; x) echo x > $o/base.art ;; esac
}
need() { compile_needed $P "$1" && echo 1 || echo 0; }
chk() { # dir filter art flag want
    setp "$1" "$2" "$3"; g=$(need "$4"); [ "$g" = "$5" ] || fail "dir -$1 filter=$2 art=$3 flag=${4:-none}: compile_needed=$g want $5"
}
# 1
chk 1 speed-profile x "" 0
chk 2 speed-profile x "" 0
chk 1 space x "" 0
chk 1 speed none "" 0
chk 1 everything none "" 0
# 2
chk 1 speed-profile empty "" 1
chk 1 speed-profile none "" 1
chk 1 interpret-only x "" 1
# 3
chk 1 speed-profile x stale 1
chk 1 speed-profile x force 1
chk 3 speed-profile x "" 1
APP_AOT_CLOUD=0; chk 1 speed-profile x "" 1; unset APP_AOT_CLOUD
: > $W/compile.nocode.$P; chk 1 speed-profile x "" 1; rm -f $W/compile.nocode.$P
# 4 和 aot_fetch_pkg 的快速跳过一致
for d in 1 2 3; do for f in speed-profile space speed everything interpret-only verify-at-runtime; do for a in x empty none; do
    setp $d $f $a
    compile_aot_done $P && x=1 || x=0
    aot_fetch_pkg $P && y=1 || y=0
    [ "$x" = "$y" ] || fail "dir -$d filter=$f art=$a: compile_aot_done=$x aot_fetch_pkg=$y"
done; done; done
echo "compile-aot-done: ok"
