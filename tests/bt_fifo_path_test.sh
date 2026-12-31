#!/bin/sh
# #767：Mini 上蓝牙翻页器翻页没有动画。按键桥默认往完整版的管道发翻页方向，Mini 必须把自己的路径传给它；
# 设了 VDBTKEYS_BIN（要打进包的那一份）时再确认程序认得这两个参数（老程序会不声不响地忽略）。
cd "$(dirname "$0")/.." || exit 2
f=0
l=$(sed -n '/\$VD\/bin\/vdbtkeys \$W\/bt.log/,/bt.pid/p' host/boot/lib/bt.sh)
case "$l" in *'--epd-fifo $X/epd.fifo'*) echo "ok   方向提示发到 Mini 的显示桥" ;; *) echo "FAIL 没传 --epd-fifo"; f=1 ;; esac
case "$l" in *'--inject $W/inject'*) echo "ok   提频请求发到 Mini 的触摸前端" ;; *) echo "FAIL 没传 --inject"; f=1 ;; esac
grep -q -- '--epd-fifo $X/epd.fifo' host/boot/lib/input.sh && grep -q -- '--inject $W/inject' host/boot/lib/input.sh \
    && echo "ok   和触摸前端用的是同一对管道" || { echo "FAIL 和 input.sh 的路径不一致"; f=1; }
if [ -n "$VDBTKEYS_BIN" ]; then
    grep -q -e '--epd-fifo' "$VDBTKEYS_BIN" && echo "ok   程序认得 --epd-fifo" || { echo "FAIL $VDBTKEYS_BIN 是旧程序"; f=1; }
fi
exit $f
