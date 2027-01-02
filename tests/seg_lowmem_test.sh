#!/bin/sh
# 分词子进程（:seg）：所有机型默认停用，WR_SEG=1 时保留；其它停用项不受影响
REPO=$(cd "$(dirname "$0")/.." && pwd); fail=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
VD=$T/vd; SYS=$T/sys; X=$T/x; W=$T/w; mkdir -p $VD/boot $SYS $X $W; cp "$REPO/host/boot/appslim.conf" $VD/boot/
. "$REPO/host/boot/lib/appslim.sh"
SEG=com.tencent.weread.reader.segment.aidl.SegmentService; P=com.tencent.weread.eink
for vc in 10244588 10245900; do for lm in 0 1; do
    lowmem_ram() { return $lm; }
    WR_SEG=; appslim_rows $P $vc | grep -qxF $SEG || { echo "FAIL $vc lm=$lm 没停 :seg"; fail=1; }
    a=$(appslim_rows $P $vc | grep -vxF $SEG)
    WR_SEG=1; appslim_rows $P $vc | grep -qF SegmentService && { echo "FAIL $vc lm=$lm WR_SEG=1 还停 :seg"; fail=1; }
    [ "$a" = "$(appslim_rows $P $vc)" ] || { echo "FAIL 其它停用项变了"; fail=1; }
done; done
# 清单不能被截断（2027-01-02 改这几行时把后面 9 个应用一起丢了，没有测试发现）：每个应用的开关行和组件行都要在
for p in com.dragon.read com.jjwxc.reader com.douban.book.reader com.duokan.einkreader com.tencent.weread.eink com.zhangyue.read.iReader.eink \
    com.zhangyue.iReader.Eink com.flyersoft.moonreaderp com.ichi2.anki com.eusoft.eudic net.cpwxw.cpfiction; do
    grep -qE "^$p [^ ]+ @default=" "$REPO/host/boot/appslim.conf" && [ "$(grep -cE "^$p [^ ]+ [A-Za-z]" "$REPO/host/boot/appslim.conf")" -ge 1 ] || { echo "FAIL 清单里少了 $p"; fail=1; }
done
[ "$(grep -c '@default=' "$REPO/host/boot/appslim.conf")" -ge 15 ] || { echo "FAIL 清单的应用少于 15 个"; fail=1; }
[ $fail = 0 ] && echo "PASS seg_lowmem_test"; exit $fail
