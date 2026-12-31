#!/bin/sh
# #675：st_back 算“能还给 Kindle 多少”，mini-give-back 命令只用宿主算的数、不收参数
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; fail=0
ck() { [ "$2" = "$3" ] || { echo "FAIL: $1: want [$2] got [$3]"; fail=1; }; }
: > $T/img
run() { # 镜像MB 已用MB → st_back 的输出
    ( VD=$T; SYS=$T/sys; SYSTEM_IMG=$T/img; W=$T; X=$T/x; . host/boot/lib/storage.sh; SG_TARGET=1280
      ST_LOCK=$T/lock; ST_STATE=$T/state; ST_PENDING=$T/pending
      st_mounted() { [ ! -f $T/nomount ]; }; st_tool() { [ ! -f $T/notool ]; }
      eval "st_calc() { ST_IMG=$1; ST_FS_USED=$2; ST_MIN=$(( ($2 * 103 / 100 + 391) / 64 * 64 )); }"
      st_back )
}
ck "扩过、删了书" "768 1280" "$(run 2048 600)"
ck "扩过、书还在" "0 0" "$(run 2048 1500)"
ck "扩过两次、删了一部分" "576 1984" "$(run 2560 1340)"
ck "没扩过" "0 0" "$(run 1280 500)"
ck "省得太少" "0 0" "$(run 1500 500)"
touch $T/nomount; ck "没挂着" "0 0" "$(run 2048 600)"; rm $T/nomount
touch $T/notool; ck "没有工具" "0 0" "$(run 2048 600)"; rm $T/notool
touch $T/pending; ck "有待做的扩容" "0 0" "$(run 2048 600)"; rm $T/pending
mkdir $T/lock; ck "正在调整" "0 0" "$(run 2048 600)"; rmdir $T/lock
# 还完以后离自动扩容的线要远（不然刚还就又扩）
lo=$(sed -n 's/^ST_LOW=\([0-9]*\).*/\1/p' host/boot/lib/storage.sh); bf=$(sed -n 's/^ST_BACK_FREE=\([0-9]*\).*/\1/p' host/boot/lib/storage.sh)
[ "${bf:-0}" -ge $((${lo:-200} * 2)) ] || { echo "FAIL: ST_BACK_FREE=$bf too close to ST_LOW=$lo"; fail=1; }
l=$(grep -n '^        mini-give-back)' host/boot/lib/cmd.sh | cut -d: -f1)
[ -n "$l" ] || { echo "FAIL: no mini-give-back command"; fail=1; }
sed -n "${l:-1},$((${l:-1} + 2))p" host/boot/lib/cmd.sh | grep -q '\$a' && { echo "FAIL: mini-give-back takes an argument from the FIFO"; fail=1; }
P=android/MiniStub/src/com/veradroid/mini
grep -q 'sendCmd("mini-give-back")' $P/MiniPanelActivity.java && grep -q 'offerGiveBack(KfbBridge.readGiveBackMb())' $P/MiniPanelActivity.java || { echo "FAIL: panel does not offer it"; fail=1; }
b=$(grep -n 'mini-back"' host/boot/lib/cmd.sh | head -1 | cut -d: -f1); r=$(grep -n '"\$X/ctl/mini-clean.result.tmp' host/boot/lib/cmd.sh | head -1 | cut -d: -f1)
[ -n "$b" ] && [ "$b" -lt "$r" ] || { echo "FAIL: mini-back must be written before the clean result"; fail=1; }
[ $fail = 0 ] && echo "storage-give-back-test: OK"
exit $fail
