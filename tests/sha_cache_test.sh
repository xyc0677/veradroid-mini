#!/bin/sh
# 开机路径上的 sha256 缓存（perf/mini，host/boot/lib/common.sh vd_sha256c、slim.sh slim_sha）在电脑上跑一遍：
#  1. 同一个文件第二次起不再调 sha256sum（命中缓存），结果和现算的一样
#  2. 文件内容 / 大小 / 时间变了：重算
#  3. 系统盘里的文件（$R/…）：system.sqsh 换了（OTA）也重算，哪怕 boot.art 本身的大小 / 时间 / inode 都没变
#  4. 缓存文件里的坏行、别人的路径都不影响结果；重写时缓存最多留 31 行
#  5. slim_bootart_guard + slim_seed_aot 连跑三次（开机前一次、开机后两次）：boot.art、base.apk 各只真正算一次
# 用法：sh tests/sha_cache_test.sh   全过返回 0
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p $T/bin $T/sys/data $T/sys/rootfs/system/framework/arm $T/sys/rootfs/system/etc/veradroid/aot/com.tencent.weread.eink \
    $T/sys/data/app/com.tencent.weread.eink-1 $T/w
REAL=$(command -v sha256sum 2>/dev/null)
[ -n "$REAL" ] || { echo "SKIP: no sha256sum on this machine"; exit 0; }
# 计数的 sha256sum：每次真算记一行
cat > $T/bin/sha256sum <<EOF
#!/bin/sh
echo "\$*" >> $T/sha.calls
exec $REAL "\$@"
EOF
chmod 755 $T/bin/sha256sum
# macOS 的 stat 没有 -c：换成 GNU 风格的小包装（真机是 busybox stat，支持 -L -c）
if ! stat -L -c %s / >/dev/null 2>&1; then
    cat > $T/bin/stat <<'EOF'
#!/bin/sh
f=; for a in "$@"; do f=$a; done
fmt=; while [ $# -gt 0 ]; do case "$1" in -c) fmt=$2; shift 2 ;; *) shift ;; esac; done
s=$(/usr/bin/stat -L -f '%z' "$f") || exit 1; m=$(/usr/bin/stat -L -f '%m' "$f"); i=$(/usr/bin/stat -L -f '%i' "$f")
echo "$fmt" | sed "s/%s/$s/; s/%Y/$m/; s/%i/$i/"
EOF
    chmod 755 $T/bin/stat
fi
PASS=0; FAIL=0
res() { if [ "$1" = ok ]; then PASS=$((PASS + 1)); echo "PASS $2"; else FAIL=$((FAIL + 1)); echo "FAIL $2: $3"; fi; }
calls() { grep -c "$1" $T/sha.calls 2>/dev/null || echo 0; }
OUT=$(T=$T REPO_DIR=$REPO_DIR PATH="$T/bin:$PATH" sh -c '
    . "$REPO_DIR/host/boot/lib/common.sh" >/dev/null 2>&1
    . "$REPO_DIR/host/boot/lib/slim.sh"
    SYS=$T/sys R=$T/sys/rootfs W=$T/w VD=$T/vd LOG=/dev/null; PATH="$T/bin:$PATH"
    t() { :; }
    f=$T/sys/data/app/com.tencent.weread.eink-1/base.apk
    head -c 300000 /dev/urandom > $f
    want=$('"$REAL"' $f | cut -d" " -f1)
    a=$(vd_sha256c $f); b=$(vd_sha256c $f)
    echo "c1 $([ "$a" = "$want" ] && [ "$b" = "$want" ] && echo ok || echo bad) $(grep -c base.apk $T/sha.calls)"
    sleep 1; echo x >> $f; want2=$('"$REAL"' $f | cut -d" " -f1)
    c=$(vd_sha256c $f)
    echo "c2 $([ "$c" = "$want2" ] && echo ok || echo bad) $(grep -c base.apk $T/sha.calls)"
    ba=$R/system/framework/arm/boot.art; head -c 50000 /dev/urandom > $ba
    : > $SYS/system.sqsh; vd_sha256c $ba >/dev/null; vd_sha256c $ba >/dev/null; n1=$(grep -c boot.art $T/sha.calls)
    sleep 1; echo y > $SYS/system.sqsh; vd_sha256c $ba >/dev/null; n2=$(grep -c boot.art $T/sha.calls)
    echo "c3 $([ $n1 = 1 ] && [ $n2 = 2 ] && echo ok || echo bad) $n1/$n2"
    printf "garbage\n%s 1:2:3 zz\n" "$f" >> $SYS/data/.vd-sha-cache
    i=0; while [ $i -lt 40 ]; do echo "/x/$i 1:1:1 $want" >> $SYS/data/.vd-sha-cache; i=$((i + 1)); done
    d=$(vd_sha256c $f); e=$(vd_sha256c /nonexistent 2>/dev/null)
    echo z > $T/sys/data/g; vd_sha256c $T/sys/data/g >/dev/null     # 没命中：重写缓存，顺带截到 31 行
    echo "c4 $([ "$d" = "$want2" ] && [ -z "$e" ] && [ $(wc -l < $SYS/data/.vd-sha-cache) -le 31 ] && echo ok || echo bad) lines=$(wc -l < $SYS/data/.vd-sha-cache)"
    # 5：真实流程。种子 meta 故意对不上 apk（现场最常见：用户装的版本没有镜像里的种子）
    rm -f $SYS/data/.vd-sha-cache $SYS/system.sqsh; : > $T/sha.calls
    S=$R/system/etc/veradroid/aot/com.tencent.weread.eink; echo odex > $S/base.odex; echo art > $S/base.art
    printf "apk_sha256=%064d\nboot_art_sha256=%s\n" 0 "$('"$REAL"' $ba | cut -d" " -f1)" > $S/meta.txt
    slim_bootart_guard; slim_seed_aot; slim_seed_aot
    echo "c5 $([ $(grep -c boot.art $T/sha.calls) = 1 ] && [ $(grep -c base.apk $T/sha.calls) = 1 ] && echo ok || echo bad) boot=$(grep -c boot.art $T/sha.calls) apk=$(grep -c base.apk $T/sha.calls)"
' 2>&1)
for c in c1 c2 c3 c4 c5; do
    l=$(printf '%s\n' "$OUT" | grep "^$c ")
    case "$l" in "$c ok"*) res ok "$c" ;; *) res bad "$c" "${l:-$OUT}" ;; esac
done
# c1 / c2 的调用次数：第一次 1，第二次命中缓存仍是 1；内容变了以后 2
printf '%s\n' "$OUT" | grep -q '^c1 ok 1$' && res ok c1-count || res bad c1-count "$(printf '%s\n' "$OUT" | grep '^c1')"
printf '%s\n' "$OUT" | grep -q '^c2 ok 2$' && res ok c2-count || res bad c2-count "$(printf '%s\n' "$OUT" | grep '^c2')"
echo "sha_cache_test: $PASS passed, $FAIL failed"
[ $FAIL = 0 ]
