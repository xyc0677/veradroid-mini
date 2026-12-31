#!/bin/sh
# ANR 不立刻杀进程（完整版 S1 + S13 移植到 Mini，perf/anr-nokill）：
#  1. container.sh 的 anrfix_prepare：镜像里 services.jar / services.odex 的 md5 对得上才用差分拼出补丁版、核对 md5、绑上去；
#     认不出的镜像 / 拼坏了 / 绑不上都照旧用镜像里的；第二次开机只看大小 / 时间不再算 md5；ANR_FIX=0 卸掉、删掉 $SYS/anrfix；
#  2. container_start 调它；sqsh_umount 卸这两个绑定；冷启动预读改读 $SYS/anrfix 里的 odex；
#  3. 启动包里的差分（bin/anrfix-*.vdp.gz）格式完整、长度对；bin/vdpatch 是静态 ARM、没有除法指令；生成工具在 tools/anrfix/。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
CT=host/boot/lib/container.sh

T=$(mktemp -d /tmp/anrfix-test.XXXXXX)
trap 'rm -rf "$T"' EXIT
fns() { for fn in "$@"; do awk -v f="$fn" '$0 ~ "^" f "\\(\\) \\{" { p = 1 } p { print } p && /^}/ { exit }' "$CT"; done; }
grep -E '^ANRFIX_[A-Z_]+=' "$CT" > "$T/lib.sh"
fns anrfix_md5 anrfix_unbind anrfix_build anrfix_prepare >> "$T/lib.sh"
for fn in anrfix_md5 anrfix_unbind anrfix_build anrfix_prepare; do grep -q "^$fn() {" "$T/lib.sh" || F "container.sh: no $fn"; done

# --- 1. 常量：原 jar 一个、三个家族的 odex 各一对，都是 32 位十六进制
. "$T/lib.sh"
echo "$ANRFIX_JAR_ORIG $ANRFIX_JAR_NEW" | grep -qE '^[0-9a-f]{32} [0-9a-f]{32}$' || F "ANRFIX_JAR_* not md5"
for fam in pw6 k49 legacy; do
    echo " $ANRFIX_ODEX " | grep -qE " $fam:[0-9a-f]{32}:[0-9a-f]{32} " || F "ANRFIX_ODEX has no $fam pair"
done
[ "$ANRFIX_J" = system/framework/services.jar ] && [ "$ANRFIX_O" = system/framework/oat/arm/services.odex ] || F "ANRFIX_J / ANRFIX_O paths"

# --- 2. 逻辑：假环境（mount / umount 记日志；vdpatch 用假的：把“期望结果”文件拷出去）
command -v md5sum >/dev/null 2>&1 || md5sum() { md5 -q | sed 's/$/  -/'; }
stat -c %s /dev/null >/dev/null 2>&1 || stat() { shift 2; for _f in "$@"; do echo "$(wc -c < "$_f" | tr -d ' ').$(cksum < "$_f" | cut -d' ' -f1)"; done; }
VD=$T/vd; SYS=$T/sys; R=$SYS/rootfs; VD_MOUNTS=$T/mounts
mkdir -p $VD/bin $R/system/framework/oat/arm $T/want
: > $VD_MOUNTS
t() { echo "$*" >> "$T/log"; }
mount() { echo "mount $*" >> "$T/mlog"; [ -n "${MOUNT_FAIL:-}" ] && return 1; case "$1" in --bind) echo "x $3 bind" >> $VD_MOUNTS ;; esac; return 0; }
umount() { echo "umount $*" >> "$T/mlog"; _um=$1; [ "$_um" = -l ] && _um=$2; grep -v " $_um " $VD_MOUNTS > $VD_MOUNTS.n; mv $VD_MOUNTS.n $VD_MOUNTS; }
printf 'orig-jar' > $R/$ANRFIX_J; printf 'orig-odex-k49' > $R/$ANRFIX_O
printf 'new-jar' > $T/want/services.jar; printf 'new-odex-k49' > $T/want/services.odex
m() { md5sum < "$1" | cut -c1-32; }
W=$T; ANRFIX_JAR_ORIG=$(m $R/$ANRFIX_J); ANRFIX_JAR_NEW=$(m $T/want/services.jar)
ANRFIX_ODEX="pw6:00000000000000000000000000000001:00000000000000000000000000000002 k49:$(m $R/$ANRFIX_O):$(m $T/want/services.odex) legacy:00000000000000000000000000000003:00000000000000000000000000000004"
cat > $VD/bin/vdpatch <<EOF
#!/bin/sh
cat > /dev/null
echo "\$1" >> $T/vdpatch.log
[ -n "\${VDPATCH_FAIL:-}" ] && exit 3
case "\$2" in *.jar) cp $T/want/services.jar "\$2" ;; *) cp $T/want/services.odex "\$2" ;; esac
EOF
chmod 755 $VD/bin/vdpatch
for f in jar pw6 k49 legacy; do echo x | gzip > $VD/bin/anrfix-$f.vdp.gz; done
ANRFIX_RESERVE_KB=0
unset ANR_FIX
reset() { : > $T/log; : > $T/mlog; : > $T/vdpatch.log; : > $VD_MOUNTS; }

# 2a. 第一次：拼出来、绑上
reset; anrfix_prepare
[ "$(cat $SYS/anrfix/services.jar)" = new-jar ] && [ "$(cat $SYS/anrfix/services.odex)" = new-odex-k49 ] || F "2a: patched files not built"
[ -s $SYS/anrfix/ready ] || F "2a: no ready marker"
grep -q "mount --bind $SYS/anrfix/services.jar $R/$ANRFIX_J" $T/mlog && grep -q "mount --bind $SYS/anrfix/services.odex $R/$ANRFIX_O" $T/mlog || F "2a: not bound"
grep -q "anrfix-k49" $T/log || grep -q "(k49)" $T/log || F "2a: family not logged: $(cat $T/log)"
[ "$(grep -c . $T/vdpatch.log)" = 2 ] || F "2a: vdpatch not run twice"

# 2b. 已经绑着（重启 Android）：什么都不做
: > $T/mlog; : > $T/vdpatch.log; anrfix_prepare
[ -s $T/mlog ] && F "2b: rebound while already bound: $(cat $T/mlog)"
[ -s $T/vdpatch.log ] && F "2b: rebuilt while bound"

# 2c. 第二次冷启动：镜像没变，不再拼（也不再算原文件 md5：把常量弄坏也照样用）
reset; _keep=$ANRFIX_JAR_ORIG; ANRFIX_JAR_ORIG=ffffffffffffffffffffffffffffffff; anrfix_prepare; ANRFIX_JAR_ORIG=$_keep
[ -s $T/vdpatch.log ] && F "2c: rebuilt although the image did not change"
grep -q "mount --bind $SYS/anrfix/services.odex" $T/mlog || F "2c: cached copy not bound"

# 2d. ANR_FIX=0：卸掉、删掉；再开回来重新拼
(ANR_FIX=0; anrfix_prepare)
grep -q " $R/$ANRFIX_O " $VD_MOUNTS && F "2d: still bound with ANR_FIX=0"
[ -d $SYS/anrfix ] && F "2d: \$SYS/anrfix not removed with ANR_FIX=0"
grep -q "ANR_FIX=0" $T/log || F "2d: restore not logged"
reset; anrfix_prepare
[ -s $SYS/anrfix/services.odex ] && grep -q " $R/$ANRFIX_O " $VD_MOUNTS || F "2d: not re-enabled after ANR_FIX back to 1"

# 2e. 镜像换了版本（odex md5 认不出）：旧副本作废，不绑
reset; printf 'other-odex' > $R/$ANRFIX_O; anrfix_prepare
[ -d $SYS/anrfix ] && F "2e: stale copy kept for an unknown image"
grep -q "mount --bind" $T/mlog && F "2e: bound on an unknown image"
grep -q "not a known version" $T/log || F "2e: not logged"
printf 'orig-odex-k49' > $R/$ANRFIX_O

# 2f. jar 认不出
reset; printf 'other-jar' > $R/$ANRFIX_J; anrfix_prepare
grep -q "mount --bind" $T/mlog && F "2f: bound on an unknown services.jar"
printf 'orig-jar' > $R/$ANRFIX_J

# 2g. vdpatch 失败 / 拼出来 md5 不对：清干净、不绑
reset; (export VDPATCH_FAIL=1; anrfix_prepare)
[ -d $SYS/anrfix ] || [ -d $SYS/anrfix.new ] && F "2g: leftovers after vdpatch failure"
grep -q "mount --bind" $T/mlog && F "2g: bound after vdpatch failure"
reset; printf 'broken' > $T/want/services.odex.b; mv $T/want/services.odex $T/want/services.odex.ok; mv $T/want/services.odex.b $T/want/services.odex
anrfix_prepare
[ -d $SYS/anrfix ] && F "2g: kept a copy with the wrong md5"
grep -q "mount --bind" $T/mlog && F "2g: bound a copy with the wrong md5"
mv $T/want/services.odex.ok $T/want/services.odex

# 2h. 空间不够：不拼
reset; (ANRFIX_RESERVE_KB=999999999; anrfix_prepare)
[ -d $SYS/anrfix ] && F "2h: built although the disk is full"
grep -q "not enough room" $T/log || F "2h: low space not logged"

# 2i. 绑不上：两个都卸掉，照旧启动
reset; (MOUNT_FAIL=1; anrfix_prepare)
grep -q "binding the patched services failed" $T/log || F "2i: bind failure not logged"

# 2j. 没有差分（旧启动包）/ 镜像里没有这两个文件：什么都不做
reset; rm -f $SYS/anrfix/ready; mv $VD/bin/vdpatch $VD/bin/vdpatch.x; anrfix_prepare
grep -q "mount --bind" $T/mlog && F "2j: bound without vdpatch"
mv $VD/bin/vdpatch.x $VD/bin/vdpatch

# --- 3. 接线
awk '/^container_start\(\) \{/{p=1} p&&/^}/{exit} p' "$CT" | grep -q '^    anrfix_prepare' || F "container_start does not call anrfix_prepare"
awk '/^container_start\(\) \{/{p=1} p&&/^}/{exit} p' "$CT" | awk '/anrfix_prepare/{a=NR} /unshare -m/{b=NR} END{exit !(a && b && a<b)}' || F "anrfix_prepare must run before the container is unshared"
awk '/^sqsh_umount\(\) \{/{p=1} p&&/^}/{exit} p' host/boot/lib/squashfs.sh | grep -q 'system/framework/oat/arm/services.odex' || F "sqsh_umount does not unmount the odex bind"
awk '/^sqsh_umount\(\) \{/{p=1} p&&/^}/{exit} p' host/boot/lib/squashfs.sh | grep -q 'system/framework/services.jar' || F "sqsh_umount does not unmount the jar bind"
grep -q '_pf_svc=\$SYS/anrfix/services.odex' host/boot/veradroid.sh || F "prefetch still reads the image odex when the patched one is used"

# --- 4. 启动包里的文件
for f in jar pw6 k49 legacy; do
    [ -s host/bin/anrfix-$f.vdp.gz ] || { F "host/bin/anrfix-$f.vdp.gz missing"; continue; }
    # 格式完整：魔数、三元组直到结束标记、输出长度 = 头里的长度
    gunzip -c host/bin/anrfix-$f.vdp.gz | python3 -c '
import sys, struct
d = sys.stdin.buffer.read(); assert d[:4] == b"VDP1", "magic"
n = struct.unpack_from("<I", d, 4)[0]; o = 8; w = 0
while True:
    x, y, z = struct.unpack_from("<IIi", d, o); o += 12
    if x == y == z == 0: break
    o += x + y; w += x + y
assert o == len(d) and w == n, (o, len(d), w, n)
print(n)' > $T/len.$f 2>$T/err.$f || F "host/bin/anrfix-$f.vdp.gz malformed: $(cat $T/err.$f)"
done
[ "$(cat $T/len.jar 2>/dev/null)" = 3097991 ] || F "anrfix-jar.vdp.gz output length $(cat $T/len.jar 2>/dev/null) != 3097991"
_tot=0; for f in jar pw6 k49 legacy; do _tot=$((_tot + $(wc -c < host/bin/anrfix-$f.vdp.gz))); done
[ $_tot -lt 1048576 ] || F "anrfix patches too big for the boot package: $_tot bytes"
V=host/bin/vdpatch
[ -s $V ] && [ "$(wc -c < $V)" -lt 16384 ] || F "host/bin/vdpatch missing or not the tiny static build"
[ "$(od -An -tx1 -j0 -N4 $V | tr -d ' ')" = 7f454c46 ] && [ "$(od -An -tx1 -j18 -N1 $V | tr -d ' ')" = 28 ] || F "host/bin/vdpatch is not an ARM ELF"
for cand in arm-linux-gnueabihf-objdump llvm-objdump /opt/homebrew/opt/llvm/bin/llvm-objdump; do
    command -v $cand >/dev/null 2>&1 || continue
    $cand -d $V 2>/dev/null | grep -qE '[[:space:]](sdiv|udiv)[[:space:]]' && F "host/bin/vdpatch has idiv"
    $cand -p $V 2>/dev/null | grep -q INTERP && F "host/bin/vdpatch is not static"
    break
done
for f in tools/vdpatch.c tools/anrfix/build.sh tools/anrfix/mkjar.py tools/anrfix/mkvdp.py; do [ -s $f ] || F "$f missing"; done
# 升级换了新补丁以后，旧补丁拼出来的缓存要重拼：ready 签名里带补丁版本
grep -q 'af_sig="$(stat -c %s.%Y .*)$ANRFIX_JAR_NEW"' host/boot/lib/container.sh || F "ready signature does not include the patch version: an updated boot package would keep the old patched services"
grep -q 'dex2oat32' tools/anrfix/build.sh || F "build.sh must use the 32-bit host dex2oat (image odex header says dex2oat-host=X86)"

[ $fail = 0 ] && echo "anrfix_test: OK"
exit $fail
