#!/bin/sh
# 系统盘镜像文件比里面的文件系统短（#711：自动扩容做完之后死机，重启后文件回到扩容前的大小）：
#  - st_short 认得出来；st_unshort 把文件补回去、完整检查，原来的文件还在
#  - 空间不够：不动文件，SM_ERR=short，SM_NEED 是还差多少 MB
#  - storage_mount 只在 e2fsck -p 不通过时才查（正常启动没有额外开销），而且在 -y 之前
cd "$(dirname "$0")/.."
PATH=$PATH:/sbin:/usr/sbin:/opt/homebrew/opt/e2fsprogs/sbin:/usr/local/opt/e2fsprogs/sbin
for c in mke2fs e2fsck debugfs; do command -v $c >/dev/null 2>&1 || { echo "SKIP: no $c"; exit 0; }; done
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; fail=0
ck() { [ "$2" = "$3" ] || { echo "FAIL: $1: want [$2] got [$3]"; fail=1; }; }
mkdir -p $T/bin
# 测试机不一定是 GNU coreutils：stat -c / truncate / df 用替身
cat > $T/bin/stat <<'E'
#!/usr/bin/env python3
import os, sys
a = sys.argv[1:]
if a[:2] == ['-c', '%s']: print(os.path.getsize(a[2]))
else: sys.exit(1)
E
cat > $T/bin/df <<E
#!/bin/sh
echo "Filesystem 1024-blocks Used Available Capacity Mounted"; echo "x 999999 1 \$((\$(cat $T/free) * 1024)) 1% /mnt/base-us"
E
printf '#!/bin/sh\nexit 0\n' > $T/bin/sync; cp $T/bin/sync $T/bin/sleep; chmod +x $T/bin/*
PATH=$T/bin:$PATH
for e in mini; do
    I=$T/$e.img; rm -f $I
    dd if=/dev/zero of=$I bs=1048576 count=64 2>/dev/null
    mke2fs -q -F -t ext4 -b 4096 $I >/dev/null 2>&1 || { echo "FAIL: mke2fs"; exit 1; }
    echo "hello $e" > $T/f; debugfs -w -R "write $T/f keep.txt" $I >/dev/null 2>&1
    ( VD=$T; SYS=$T/sys; SYSTEM_IMG=$I; W=$T; X=$T/x; ST_OWNER=
      . host/boot/lib/storage.sh
      ST_LOG=$T/log; ST_LAST=$T/last; ST_STATE=$T/state; st_isfat() { return 0; }
      st_short && echo "short=1" || echo "short=0"
      python3 -c "import os,sys; os.truncate(sys.argv[1], 48*1048576)" $I
      st_short && echo "short=1" || echo "short=0"
      e2fsck -p $I >/dev/null 2>&1; [ $? -ge 4 ] && echo "preen=refused" || echo "preen=ok"
      echo 10 > $T/free; SM_ERR=; st_unshort; echo "nospace rc=$? err=$SM_ERR need=$SM_NEED size=$(st_img_mb)"
      echo 500 > $T/free; SM_ERR=; st_unshort; echo "repair rc=$? err=$SM_ERR size=$(st_img_mb)"
      st_short && echo "short=1" || echo "short=0"
      e2fsck -p $I >/dev/null 2>&1; echo "clean=$?"
      echo "file=$(debugfs -R 'cat keep.txt' $I 2>/dev/null)"
      sed -n 's/^reason=/reason=/p' $T/last ) > $T/out.$e 2>&1
    ck "$e" "short=0
short=1
preen=refused
nospace rc=1 err=short need=22 size=48
repair rc=0 err= size=64
short=0
clean=0
file=hello $e
reason=file-was-short" "$(cat $T/out.$e)"
    c=host/boot/lib/common.sh
    a=$(grep -n 'st_unshort || return 1' $c | cut -d: -f1); b=$(grep -n 'retry with -y' $c | cut -d: -f1); p=$(grep -n 'e2fsck -p "\$SYSTEM_IMG"' $c | cut -d: -f1)
    [ -n "$a" ] && [ "$p" -lt "$a" ] && [ "$a" -lt "$b" ] || { echo "FAIL: $e: repair is not between e2fsck -p and -y"; fail=1; }
    sed -n '/^storage_mount || {/,/^}/p' host/boot/veradroid.sh > $T/n
    [ "$(grep -c 'vd_notice' $T/n)" -ge 4 ] || { echo "FAIL: $e: notices"; fail=1; }
done
# 安装器自带的一份：变短的补回去，正常的 / 不是 ext 的不动，空间不够说还差多少；放在挂载之前
for b in bootstrap-mini; do
    F=installer/$b.sh; I=$T/$b.img
    sed -n '/^# BEGIN vd_img_unshort/,/^# END vd_img_unshort/p' $F > $T/fn.sh; [ -s $T/fn.sh ] || { echo "FAIL: $b: no vd_img_unshort"; fail=1; continue; }
    dd if=/dev/zero of=$I bs=1048576 count=64 2>/dev/null; mke2fs -q -F -t ext4 -b 4096 $I >/dev/null 2>&1
    echo "hi $b" > $T/f; debugfs -w -R "write $T/f keep.txt" $I >/dev/null 2>&1
    ( SYSTEM_IMG=$I; VD=$T; say() { :; }; set -eu; . $T/fn.sh; set +e
      sz() { stat -c %s $I | awk '{ print $1 / 1048576 }'; }
      echo 500 > $T/free; vd_img_unshort; echo "whole rc=$? $(sz)"
      python3 -c "import os,sys; os.truncate(sys.argv[1], 48*1048576)" $I
      echo 10 > $T/free; vd_img_unshort; echo "nospace rc=$? need=$VSU_NEED $(sz)"
      echo 500 > $T/free; vd_img_unshort; echo "repair rc=$? $(sz)"
      e2fsck -p $I >/dev/null 2>&1; echo "clean=$? $(debugfs -R 'cat keep.txt' $I 2>/dev/null)"
      python3 -c "import os,sys; o=48*1048576+300000; os.truncate(sys.argv[1], o); f=open(sys.argv[1],'r+b'); f.seek(o-7); f.write(b'TAILEND')" $I
      vd_img_unshort; echo "odd rc=$? $(sz) $(dd if=$I bs=1 skip=$((48 * 1048576 + 299993)) count=7 2>/dev/null)"
      dd if=/dev/zero of=$I bs=1048576 count=2 2>/dev/null; vd_img_unshort; echo "notext rc=$? $(sz)" ) > $T/out.$b 2>&1
    sed -i.b '/^\[install\]/d' $T/out.$b
    ck "$b" "whole rc=0 64
nospace rc=1 need=22 48
repair rc=0 64
clean=0 hi $b
odd rc=0 64 TAILEND
notext rc=0 2" "$(cat $T/out.$b)"
    c=$(grep -n 'if ! vd_img_unshort' $F | cut -d: -f1); m=$(grep -n '^mini_mount_sys || die' $F | head -1 | cut -d: -f1)
    [ -n "$c" ] && [ "$c" -lt "$m" ] || { echo "FAIL: $b: not called before the mount"; fail=1; }
done
[ $fail = 0 ] && echo "storage_short_image_test: ok"; exit $fail
