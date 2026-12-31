#!/bin/sh
# R63m（完整版 R63 / #469 的 Mini 版，仿完整版 tests/aot-keep-test.sh）：Mini 安装器只在系统镜像真的变了时才清编译缓存。
#  静态：installer/bootstrap-mini.sh 不再无条件清 dalvik-cache / app oat（只在 mini_dalvik 块里、空间紧时清）；
#        写新 system.sqsh 以后先和旧的 cmp，旧镜像在 mv 之前列清单；清缓存处调 mini_dalvik_decide / mini_dalvik_clean；sh -n 通过
#  实跑（摘出 mini_dalvik 块，挂 squashfs 的函数换成按目录列，宿主上能跑）：
#   s1 新旧 system.sqsh 逐字节相同：缓存全留（只删 MiniStub 的），应用 odex 和 .vd-bootart-sha 留着
#   i1 镜像不同、但 framework / app / priv-app 清单一样（MiniStub 换了、宿主换掉的 X.vdorig 按原文件算）：全留
#   i2 别的系统文件变了、启动镜像（framework/arm/boot*.art / boot*.oat）没变：只留启动镜像的缓存和应用 odex
#   i3 启动镜像变了 / 没有旧清单 / 新镜像挂不上：照旧全清（连 app oat 和 .vd-bootart-sha）
#   e1 ext4 布局（rootfs 里有 system、没有 sqsh）：按 rootfs/system 比，结果同上
# 用法：sh tests/aot_keep_test.sh [要测的 sh]   全过返回 0
cd "$(dirname "$0")/.." || exit 2
SH=${1:-sh}
B=installer/bootstrap-mini.sh
fails=0
ok() { echo "  ok   $*"; }
bad() { echo "  FAIL $*"; fails=$((fails + 1)); }

# ---- 静态
$SH -n $B && ok "sh -n $B" || bad "sh -n $B"
blk_n=$(sed -n '/^# BEGIN mini_dalvik/,/^# END mini_dalvik/p' $B | wc -l | tr -d ' ')
[ "$blk_n" -gt 20 ] && ok "mini_dalvik block present ($blk_n lines)" || bad "mini_dalvik block missing"
# 块外不许再无条件清 dalvik-cache / app oat（只允许块后那段“空间紧时”的清理）
early=$(awk '/^# END mini_dalvik/{a=1} a' $B | grep -c 'rm -rf "$SYS/data/dalvik-cache"/\*')
[ "$early" = 1 ] && ok "dalvik-cache wiped early only once (the low-space branch)" || bad "early wipes outside the block: $early"
grep -B2 -A3 'rm -rf "$SYS/data/dalvik-cache"/\* 2>/dev/null || true$' $B | grep -q 'lt 358400' && ok "early wipe is under the low-space test" || bad "early wipe not guarded by free space"
grep -q '^mini_dalvik_decide$' $B && grep -q '^mini_dalvik_clean$' $B && ok "clean site calls decide + clean" || bad "decide/clean not called"
grep -q '^rm -rf "$SYS/data/dalvik-cache"/\* "$SYS/data/app"/\*/oat' $B && bad "old unconditional wipe still there" || ok "old unconditional wipe gone"
awk '/system.sqsh.new" 2>\/dev\/null; then$/{c=NR} /cmp -s "\$SYS\/system.sqsh" "\$SYS\/system.sqsh.new"/{c=NR} /mv -f "\$SYS\/system.sqsh.new" "\$SYS\/system.sqsh"/{ if (c && c < NR) f=1 } END { exit !f }' $B \
    && ok "new system.sqsh compared with the old one before the mv" || bad "no cmp before mv"
awk '/mini_img_sqsh_list "\$SYS\/system.sqsh" "\$MINI_DTMP\/img.old"/{c=NR} /mv -f "\$SYS\/system.sqsh.new" "\$SYS\/system.sqsh"/{ if (c && c < NR) f=1 } END { exit !f }' $B \
    && ok "old image listed before it is replaced" || bad "old image not listed before mv"

# ---- 实跑
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p $T/bin
if [ "$(uname -s)" != Linux ]; then # BSD stat
    cat > $T/bin/stat <<'EOF'
#!/bin/sh
[ "$1" = -c ] && [ "$2" = '%s %Y %n' ] && { shift 2; exec /usr/bin/stat -f '%z %m %N' "$@"; }
exec /usr/bin/stat "$@"
EOF
    chmod +x $T/bin/stat
fi
PATH=$T/bin:$PATH; export PATH
F=$T/blk.sh
sed -n '/^# BEGIN mini_dalvik/,/^# END mini_dalvik/p' $B > $F
# 宿主上不挂 squashfs：“镜像文件”里写着它对应的 system 目录
cat >> $F <<'EOF'
mini_img_sqsh_list() { [ -s "$1" ] && [ "$(cat "$1")" != BAD ] || return 1; mini_img_list "$(cat "$1")" > "$2"; [ -s "$2" ]; }
EOF

mksys() { # system 目录：一份 7.1 系统的样子
    rm -rf "$1"; mkdir -p "$1/framework/arm" "$1/framework/oat/arm" "$1/app/Foo" "$1/priv-app/MiniStub"
    echo bootart > "$1/framework/arm/boot.art"; echo bootoat > "$1/framework/arm/boot.oat"
    echo core > "$1/framework/arm/boot-core-libart.art"
    echo fw > "$1/framework/framework.jar"; echo services-orig > "$1/framework/services.jar"
    echo foo > "$1/app/Foo/Foo.apk"; echo stub > "$1/priv-app/MiniStub/MiniStub.apk"
    touch -t 202612010000 $(find "$1" -type f)
}
mkdata() { # $T/sys/data：dalvik-cache、微信读书的 odex、启动镜像标记
    rm -rf $T/sys/data; mkdir -p $T/sys/data/dalvik-cache/arm $T/sys/data/app/com.tencent.weread.eink-1/oat/arm
    for n in system@framework@boot.art system@framework@boot.oat system@framework@boot-core-libart.art \
             system@framework@services.jar@classes.dex system@app@Foo@Foo.apk@classes.dex system@priv-app@MiniStub@MiniStub.apk@classes.dex; do
        echo x > $T/sys/data/dalvik-cache/arm/$n
    done
    ln -s /system/framework/arm/boot-x.oat $T/sys/data/dalvik-cache/arm/system@framework@boot-x.oat
    echo odex > $T/sys/data/app/com.tencent.weread.eink-1/oat/arm/base.odex
    echo sha > $T/sys/data/.vd-bootart-sha
}
# run <old 来源> <new 来源> <same>：old/new = "sqsh:<目录>" / "rootfs:<目录>" / "none" / "sqsh:BAD"
run() {
    rm -rf $T/vd $T/sys/rootfs $T/sys/system.sqsh; mkdir -p $T/vd/tmp $T/sys/rootfs
    SYS=$T/sys VD=$T/vd OLD=$1 NEW=$2 SAME=${3:-} $SH -c '
        set -eu
        . "$0"
        mkdir -p "$MINI_DTMP"
        case "$OLD" in
            rootfs:*) mini_img_list "${OLD#rootfs:}" > "$MINI_DTMP/img.old" && [ -s "$MINI_DTMP/img.old" ] && MINI_OLD_IMG=$MINI_DTMP/img.old || true ;;
            sqsh:*) printf %s "${OLD#sqsh:}" > "$SYS/system.sqsh.old"
                    mini_img_sqsh_list "$SYS/system.sqsh.old" "$MINI_DTMP/img.old" && MINI_OLD_IMG=$MINI_DTMP/img.old || true ;;
        esac
        [ "$SAME" = 1 ] && MINI_SQSH_SAME=1
        case "$NEW" in
            sqsh:*) printf %s "${NEW#sqsh:}" > "$SYS/system.sqsh" ;;
            rootfs:*) rm -rf "$SYS/rootfs/system"; cp -Rp "${NEW#rootfs:}" "$SYS/rootfs/system" ;;
        esac
        mini_dalvik_decide > "$VD/log"
        echo "$MINI_KEEP_DALVIK" > "$VD/keep"
        mini_dalvik_clean
        [ ! -d "$MINI_DTMP" ] || echo "tmp left" >> "$VD/log"' $F || echo "shell failed" >> $T/vd/log
    KEEP=$(cat $T/vd/keep 2>/dev/null); LOG=$(cat $T/vd/log 2>/dev/null)
    LEFT=$(ls $T/sys/data/dalvik-cache/arm 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')
    ODEX=no; [ -f $T/sys/data/app/com.tencent.weread.eink-1/oat/arm/base.odex ] && ODEX=yes
    MARK=no; [ -f $T/sys/data/.vd-bootart-sha ] && MARK=yes
}
ALL_BUT_STUB="system@app@Foo@Foo.apk@classes.dex system@framework@boot-core-libart.art system@framework@boot-x.oat system@framework@boot.art system@framework@boot.oat system@framework@services.jar@classes.dex "
BOOT_ONLY="system@framework@boot-core-libart.art system@framework@boot-x.oat system@framework@boot.art system@framework@boot.oat "

# s1
mksys $T/old; mksys $T/new; mkdata
run sqsh:$T/old sqsh:$T/new 1
[ "$KEEP" = 1 ] && [ "$LEFT" = "$ALL_BUT_STUB" ] && [ $ODEX = yes ] && [ $MARK = yes ] \
    && ok "s1 identical system.sqsh: everything kept but MiniStub's cache" || bad "s1 keep='$KEEP' left='$LEFT' odex=$ODEX mark=$MARK log=$LOG"
case "$LOG" in *"kept (system.sqsh byte-identical"*) ok "s1 log says why" ;; *) bad "s1 log: $LOG" ;; esac

# i1：MiniStub 换了、旧镜像里 services.jar 被宿主换过（留着 .vdorig）
mksys $T/old; mksys $T/new; echo stub-new-longer > $T/new/priv-app/MiniStub/MiniStub.apk
ln $T/old/framework/services.jar $T/old/framework/services.jar.vdorig
echo services-patched-longer > $T/old/framework/services.jar.n; mv -f $T/old/framework/services.jar.n $T/old/framework/services.jar
mkdata
run sqsh:$T/old sqsh:$T/new
[ "$KEEP" = 1 ] && [ "$LEFT" = "$ALL_BUT_STUB" ] && [ $ODEX = yes ] && [ $MARK = yes ] \
    && ok "i1 listings equal (MiniStub ignored, .vdorig counted as the original): kept" || bad "i1 keep='$KEEP' left='$LEFT' odex=$ODEX log=$LOG"
case "$LOG" in *"dalvik-cache: kept (framework and system apps unchanged"*) ok "i1 log" ;; *) bad "i1 log: $LOG" ;; esac

# i2
mksys $T/old; mksys $T/new; echo foo2-longer > $T/new/app/Foo/Foo.apk; mkdata
run sqsh:$T/old sqsh:$T/new
[ "$KEEP" = boot ] && [ "$LEFT" = "$BOOT_ONLY" ] && [ $ODEX = yes ] && [ $MARK = yes ] \
    && ok "i2 system app changed, boot image same: boot image cache + app odex kept" || bad "i2 keep='$KEEP' left='$LEFT' odex=$ODEX log=$LOG"
case "$LOG" in *"wipe all but the boot image"*"app/Foo/Foo.apk"*) ok "i2 log names the change" ;; *) bad "i2 log: $LOG" ;; esac

# i3
mksys $T/old; mksys $T/new; echo bootoat-new-build > $T/new/framework/arm/boot.oat; mkdata
run sqsh:$T/old sqsh:$T/new
[ -z "$KEEP" ] && [ -z "$LEFT" ] && [ $ODEX = no ] && [ $MARK = no ] && ok "i3 boot.oat changed: all wiped" || bad "i3 keep='$KEEP' left='$LEFT' odex=$ODEX mark=$MARK"
case "$LOG" in *"wipe (boot image changed"*"framework/arm/boot.oat"*) ok "i3 log" ;; *) bad "i3 log: $LOG" ;; esac
mksys $T/new; mkdata
run none sqsh:$T/new
[ -z "$KEEP" ] && [ -z "$LEFT" ] && [ $ODEX = no ] && [ $MARK = no ] && ok "i3 no old listing: all wiped" || bad "i3 none keep='$KEEP' left='$LEFT' odex=$ODEX"
case "$LOG" in *"wipe (no old system listing"*) ok "i3 log (no old)" ;; *) bad "i3 log: $LOG" ;; esac
mksys $T/old; mkdata
run sqsh:$T/old sqsh:BAD
[ -z "$KEEP" ] && [ -z "$LEFT" ] && [ $ODEX = no ] && ok "i3 new image not mountable: all wiped" || bad "i3 bad keep='$KEEP' left='$LEFT'"
mkdata
run sqsh:BAD sqsh:$T/old
[ -z "$KEEP" ] && [ $ODEX = no ] && ok "i3 old image not mountable: all wiped" || bad "i3 oldbad keep='$KEEP'"

# e1
mksys $T/old; mksys $T/new; mkdata
run rootfs:$T/old rootfs:$T/new
[ "$KEEP" = 1 ] && [ $ODEX = yes ] && ok "e1 ext4 layout, same system: kept" || bad "e1 keep='$KEEP' log=$LOG"
mksys $T/new; echo fw-new-longer > $T/new/framework/framework.jar; mkdata
run rootfs:$T/old rootfs:$T/new
[ "$KEEP" = boot ] && [ "$LEFT" = "$BOOT_ONLY" ] && [ $ODEX = yes ] && ok "e1 ext4 layout, framework.jar changed, boot same: boot kept" || bad "e1b keep='$KEEP' left='$LEFT'"

[ "$fails" = 0 ] && { echo "aot_keep_test: all ok"; exit 0; }
echo "aot_keep_test: $fails failed"; exit 1
