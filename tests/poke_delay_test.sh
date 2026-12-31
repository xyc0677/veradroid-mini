#!/bin/sh
# action.sh poke 推后再做（翻页卡顿 #614）：触摸程序在翻页抬手那一刻起 action.sh poke，以前当场起四五个进程和应用出下一页抢 CPU。
# 现在当场只改 $W/lastinput 的时间，等 POKE_DELAY_MS（默认 1500）毫秒再给 powerd 续期。用假的 usleep / sleep / lipc-set-prop 记先后。
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
mk() { # mk <线>：临时目录 + 假命令
    rm -rf $T/w $T/vd $T/s $T/bin $T/log; mkdir -p $T/w/kfb/ctl $T/vd/boot/lib $T/s $T/bin; : > $T/log
    cat > $T/bin/usleep <<X
#!/bin/sh
echo "usleep \$1 lastinput=\$([ -f $T/w/lastinput ] && echo y || echo n)" >> $T/log
X
    cat > $T/bin/sleep <<X
#!/bin/sh
echo "sleep \$1" >> $T/log
X
    cat > $T/bin/lipc-set-prop <<X
#!/bin/sh
echo "lipc \$*" >> $T/log
X
    chmod 755 $T/bin/*
    sed -e "s#^VD=.*#VD=$T/vd#" -e "s#^W=.*#W=$T/w#" -e "s#^SYS=.*#SYS=$T/s#" host/boot/action.sh > $T/action.sh
}
run() { ( PATH=$T/bin:$PATH; export PATH; WIFI_PS=off; export WIFI_PS; "$@" sh $T/action.sh poke ) >/dev/null 2>&1; }
for l in mini; do
    # 1 默认：先记 lastinput，再等 1500 毫秒，然后才 lipc
    mk $l; run env
    [ "$(sed -n 1p $T/log)" = "usleep 1500000 lastinput=y" ] || { echo "FAIL($l) 默认应先记 lastinput 再 usleep 1500000：$(cat $T/log | tr '\n' ';')"; fail=1; }
    sed -n 2p $T/log | grep -q '^lipc -i com.lab126.powerd touchScreenSaverTimeout 1$' || { echo "FAIL($l) 等完没有给 powerd 续期：$(cat $T/log | tr '\n' ';')"; fail=1; }
    # 2 POKE_DELAY_MS=0：不等，当场做
    mk $l; run env POKE_DELAY_MS=0
    grep -q 'sleep' $T/log && { echo "FAIL($l) POKE_DELAY_MS=0 还在等：$(cat $T/log | tr '\n' ';')"; fail=1; }
    grep -q '^lipc ' $T/log || { echo "FAIL($l) POKE_DELAY_MS=0 没有续期"; fail=1; }
    [ -f $T/w/lastinput ] || { echo "FAIL($l) POKE_DELAY_MS=0 没记 lastinput"; fail=1; }
    # 3 设置文件里指定；超过 5000 按 5000；不是数字 = 不等
    mk $l; echo 'POKE_DELAY_MS=300' > $T/s/settings.conf; run env
    [ "$(sed -n 1p $T/log)" = "usleep 300000 lastinput=y" ] || { echo "FAIL($l) settings.conf 的 POKE_DELAY_MS=300 没生效：$(cat $T/log | tr '\n' ';')"; fail=1; }
    mk $l; run env POKE_DELAY_MS=90000
    [ "$(sed -n 1p $T/log)" = "usleep 5000000 lastinput=y" ] || { echo "FAIL($l) 上限 5000：$(cat $T/log | tr '\n' ';')"; fail=1; }
    mk $l; run env POKE_DELAY_MS=abc
    grep -q 'sleep' $T/log && { echo "FAIL($l) POKE_DELAY_MS=abc 应当不等"; fail=1; }
    # 4 没有 usleep 的系统：退回 sleep，向上取整到秒
    mk $l; printf '#!/bin/sh\nexit 127\n' > $T/bin/usleep; run env
    [ "$(sed -n 1p $T/log)" = "sleep 2" ] || { echo "FAIL($l) 没有 usleep 时应 sleep 2：$(cat $T/log | tr '\n' ';')"; fail=1; }
    grep -q '^lipc ' $T/log || { echo "FAIL($l) 退回 sleep 后没有续期"; fail=1; }
    # 5 屏保 / 显示桥被挡着：什么都不做（不记 lastinput、不等、不续期）
    for c in ctl saver; do
        mk $l; case $c in ctl) : > $T/w/kfb/ctl/sleep ;; saver) : > $T/w/saver_frozen ;; esac; run env
        { [ ! -s $T/log ] && [ ! -f $T/w/lastinput ]; } || { echo "FAIL($l) $c 时不该做任何事：$(cat $T/log | tr '\n' ';')"; fail=1; }
    done
    # 6 运行目录不在（记 lastinput 失败）：脚本不能就此退出，续期照做
    mk $l; rm -rf $T/w; run env POKE_DELAY_MS=0
    grep -q '^lipc ' $T/log || { echo "FAIL($l) 记不了 lastinput 时整个脚本退出了，没有续期"; fail=1; }
    # 7 别的手势不等
    mk $l; ( PATH=$T/bin:$PATH sh $T/action.sh hint back ) >/dev/null 2>&1
    grep -q 'usleep' $T/log && { echo "FAIL($l) 不是 poke 也在等"; fail=1; }
    # 8 脚本里只在开头记一次 lastinput，后面的 poke 分支不再起 touch
    [ "$(grep -c 'touch \$W/lastinput' host/boot/action.sh)" = 0 ] || { echo "FAIL($l) poke 分支还在起 touch"; fail=1; }
done
[ $fail = 0 ] && echo "poke_delay_test: PASS" || exit 1
