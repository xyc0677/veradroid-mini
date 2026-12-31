#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ANR 补丁版 services（host/boot/lib/container.sh 的 anrfix_prepare）的生成步骤，在 build host 上跑（docker vdaosp:7.1，单核、nice 19）。
# 输入：
#   线上三套 Mini 系统镜像 veradroid-mini-system-{pw6,k49,legacy}.sqsh（同一份 services.jar e54049aa，odex 各按自己的 boot 镜像编）；
#   完整版 S1 + S13 的补丁 dex（$PATCH_DEX：javac 只编改过的 AppErrors.java 三个类，dx 成 dex；做法见完整版
#   docs/perf-weread-launch.md 第 5 节和 android/small-patches.py 的 vdDeferAnr / vdRecentAnr）。Mini 的 services dex 除 SystemServer
#   外和完整版逐类相同，同一份补丁 dex 直接能用。
# 输出（$OUT）：anrfix-jar.vdp.gz、anrfix-{pw6,k49,legacy}.vdp.gz、vdpatch，以及 container.sh 里要写的 md5。
#   1. services.jar = META-INF + classes.dex（补丁 dex）+ classes2.dex（原 jar 的 classes.dex 压缩数据原样照搬，mkjar.py）；
#   2. odex：32 位 host dex2oat（dex2oat32，镜像那份 odex 头里 dex2oat-host=X86），命令行和镜像那份 odex 头里记的逐字一样，
#      路径同样放在 /stage/system 下。先用原 jar 编一次核对能逐字节复现镜像里的 odex，复现不了就停；
#   3. 差分：mkvdp.py（bsdiff 算法，需要 python 的 bsdiff4，放 venv）。设备上 gunzip -c | vdpatch 原文件 新文件。
# 用法：sh tools/anrfix/build.sh <工作目录> [补丁 dex]
set -eu
W=${1:?work dir}; PATCH_DEX=${2:-$WORK/qa/s1anr/jc/out/apperrors.dex}
T=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REL=${REL:-$CLOUD_DIR/releases}; A=${AOSP:-$AOSP_WORK}
OUT=$W/pkg; mkdir -p $W/out $OUT; chmod 777 $W/out
cp "$PATCH_DEX" $W/out/patch.dex; cp $T/mkjar.py $T/mkvdp.py $T/../vdpatch.c $W/
for f in pw6 k49 legacy; do
    [ -f $W/$f/framework/core-oj.jar ] || nice unsquashfs -n -f -d $W/$f $REL/veradroid-mini-system-$f.sqsh framework >/dev/null
done
cp $W/pw6/framework/services.jar $W/out/O.jar
python3 $W/mkjar.py $W/out/O.jar $W/out/patch.dex $W/out/N.jar
docker run --rm -u 0 --cpus=1 --memory=3g --security-opt seccomp=unconfined -v $A:/aosp:ro -v $W:/w vdaosp:7.1 bash -c '
set -e
for f in pw6 k49 legacy; do
  v=cortex-a53; [ $f = legacy ] && v=cortex-a9
  rm -rf /stage; mkdir -p /stage/system; cp -r /w/$f/framework /stage/system/; mkdir -p /stage/system/framework/oat/arm
  for m in O N; do
    cp /w/out/$m.jar /stage/system/framework/services.jar; rm -f /stage/system/framework/oat/arm/services.odex
    ANDROID_LOG_TAGS="*:e" nice -n 19 /aosp/out/host/linux-x86/bin/dex2oat32 --runtime-arg -Xms64m --runtime-arg -Xmx512m --runtime-arg -Xnorelocate --boot-image=/stage/system/framework/boot.art --dex-file=/stage/system/framework/services.jar --dex-location=/system/framework/services.jar --oat-file=/stage/system/framework/oat/arm/services.odex --android-root=/stage/system --instruction-set=arm --instruction-set-variant=$v --instruction-set-features=default --include-patch-information --no-generate-debug-info --abort-on-hard-verifier-error --compiler-filter=speed
    cp /stage/system/framework/oat/arm/services.odex /w/out/$m-$f.odex
  done
done'
[ -x $W/venv/bin/python ] || { python3 -m venv $W/venv && $W/venv/bin/pip install -q bsdiff4; }
nice $W/venv/bin/python $W/mkvdp.py $W/out/O.jar $W/out/N.jar $OUT/anrfix-jar.vdp.gz
for f in pw6 k49 legacy; do
    cmp -s $W/out/O-$f.odex $W/$f/framework/oat/arm/services.odex || { echo "ERROR: $f: original odex not reproduced, parameters differ" >&2; exit 1; }
    nice $W/venv/bin/python $W/mkvdp.py $W/out/O-$f.odex $W/out/N-$f.odex $OUT/anrfix-$f.vdp.gz
done
arm-linux-gnueabihf-gcc -Os -Wall -marm -march=armv7-a -mfloat-abi=soft -nostdlib -static -ffreestanding -fno-builtin \
    -fno-stack-protector -fno-tree-loop-distribute-patterns -Wl,--build-id=none -o $OUT/vdpatch $W/vdpatch.c
arm-linux-gnueabihf-strip $OUT/vdpatch
echo "ANRFIX_JAR_ORIG=$(md5sum < $W/out/O.jar | cut -c1-32); ANRFIX_JAR_NEW=$(md5sum < $W/out/N.jar | cut -c1-32)"
printf 'ANRFIX_ODEX="'; for f in pw6 k49 legacy; do printf '%s:%s:%s ' $f $(md5sum < $W/out/O-$f.odex | cut -c1-32) $(md5sum < $W/out/N-$f.odex | cut -c1-32); done; echo '"'
ls -l $OUT
