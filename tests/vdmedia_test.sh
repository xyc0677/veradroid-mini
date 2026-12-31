#!/bin/sh
# 三合一媒体服务 vdmedia 接进 init.kindle.rc（slim.sh media_rc_block / media_one_ok / media_svc），不需要设备。
# 用法：sh tests/vdmedia_test.sh [slim.sh 路径]   全过返回 0
cd "$(dirname "$0")/.." || exit 2
S=${1:-host/boot/lib/slim.sh}
T=$(mktemp -d) || exit 2; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
sh -n "$S" || fail syntax
VD=$T/vd; R=$T/r; SYS=$T/sys; W=$T/w; LOG=$T/log; mkdir -p $VD/bin $R/system/lib $SYS/data $W
t() { echo "$*" >> $LOG; }; sqsh_active() { return 0; }; slim_prune() { :; }; slim_unprune() { :; }
SLIM_B='# >>> vd-slim'; SLIM_E='# <<< vd-slim'
. "$S" 2>/dev/null; slim_prune() { :; }; slim_unprune() { :; }
reset() { printf 'on boot\n    x 1\n' > $R/init.kindle.rc; printf 'ro.a=1\n%s' "$1" > $R/system/build.prop; }
libs() { for l in mediaplayerservice mediaextractorservice resourcemanagerservice cameraservice stagefright_omx; do : > $R/system/lib/lib$l.so; done; }
n() { grep -c "^service $1 " $R/init.kindle.rc; }
echo v1 > $VD/bin/vdmedia; libs
# 1 slim 镜像：只加 vdmedia；程序拷进数据区且可执行；再来一次不重复
reset 'ro.vd.slim=1
'; slim_apply; slim_apply; [ "$(n vdmedia)" = 1 ] && [ "$(n mediaextractor)" = 0 ] || fail "slim image"
[ -x $SYS/data/vd-bin/vdmedia ] && cmp -s $VD/bin/vdmedia $SYS/data/vd-bin/vdmedia || fail "not copied"
grep -q '^    x 1' $R/init.kindle.rc || fail "rc body lost"
# 2 更新后换成新的
echo v2 > $VD/bin/vdmedia; slim_apply; cmp -s $VD/bin/vdmedia $SYS/data/vd-bin/vdmedia || fail "not refreshed"
# 3 普通镜像：两段都有；SLIM=0 只留 vdmedia
reset; slim_apply; [ "$(n vdmedia)" = 1 ] && [ "$(n mediaextractor)" = 1 ] || fail "plain image"
SLIM=0; slim_apply; [ "$(n vdmedia)" = 1 ] && [ "$(n mediaextractor)" = 0 ] || fail "SLIM=0"; unset SLIM
# 4 off / split / 缺库 / 没有程序：不加，已经加过的拿掉
for m in off split; do MEDIA_SVC=$m; reset 'ro.vd.slim=1
'; slim_apply; [ "$(n vdmedia)" = 0 ] || fail "MEDIA_SVC=$m"; done; unset MEDIA_SVC
reset 'ro.vd.slim=1
'; slim_apply; rm $R/system/lib/libcameraservice.so; slim_apply; [ "$(n vdmedia)" = 0 ] || fail "missing lib"; libs
rm $VD/bin/vdmedia; slim_apply; [ "$(n vdmedia)" = 0 ] || fail "no binary"; echo v1 > $VD/bin/vdmedia
# 5 media_svc：在跑就不碰；没起来退回分开的服务，相机也起
CALLS=$T/calls; adb_sh() { echo "$*" >> $CALLS; }; lowmem_ram() { return 0; }
: > $CALLS; pidof() { [ "$1" = vdmedia ]; }; media_svc; [ ! -s $CALLS ] || fail "touched services while vdmedia runs"
pidof() { return 1; }; media_svc; grep -q 'ctl.stop vdmedia' $CALLS && grep -q 'ctl.start media;.*ctl.start cameraserver' $CALLS || fail "no fallback"
: > $CALLS; MEDIA_SVC=off; media_svc; [ ! -s $CALLS ] || fail "off still starts"
echo "vdmedia_test: ok"
