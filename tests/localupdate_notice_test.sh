#!/bin/sh
# 更新文件夹：完整版的包绝不在 Mini 里安装，改名并说明；Mini 的整包只提示一次、不改名；空文件夹什么都不做（#752）
cd "$(dirname "$0")/.." || exit 1
rc=0; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; VD=$T/vd; mkdir -p $VD/update
bad() { echo "FAIL $*"; rc=1; }
{ echo 'vd_notice() { echo "NOTICE[$VN_TAG] $1" | tr "\n" " "; echo; }'; sed -n '/^lu_full=; lu_mini=/,/^fi$/p' host/boot/veradroid.sh; echo 'echo STARTED'; } > $T/run.sh
grep -q 'lu_full' $T/run.sh || bad "block not found"
grep -v '^ *#' host/boot/veradroid.sh | grep -q 'localupdate.sh' && bad "veradroid.sh must not run localupdate.sh"
run() { VD=$VD sh $T/run.sh 2>&1; }
[ "$(run)" = STARTED ] || bad "empty folder"
for f in veradroid-k49-2.10.215.tar.gz "VeraDroid-Offline (1).zip"; do
    : > "$VD/update/$f"; o=$(run); case "$o" in *"$f 是完整版的安装包"*STARTED*) ;; *) bad "full package: $o" ;; esac
    [ -f "$VD/update/$f.rejected" ] && [ ! -f "$VD/update/$f" ] || bad "$f not renamed"
    [ "$(run)" = STARTED ] || bad "$f reported twice"
done
m=veradroid-mini-k49-0.1.0.tar.gz; : > $VD/update/$m; o=$(run); case "$o" in *"$m 还没有安装"*STARTED*) ;; *) bad "mini package: $o" ;; esac
[ -f $VD/update/$m ] || bad "mini package must stay for the installer"; [ "$(run)" = STARTED ] || bad "mini package reported twice"
sed -n '/^\[ "\$MODE" = install \] && {/p' host/boot/lib/localupdate.sh | grep -q refused || bad "localupdate.sh install is not refused"
[ $rc = 0 ] && echo "localupdate_notice: ok"; exit $rc
