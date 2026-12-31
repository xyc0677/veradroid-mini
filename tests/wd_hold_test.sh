#!/bin/sh
# 唤醒后什么时候放开 system_server 的看门狗线程（freeze.sh wd_release_later）：至少 4 秒；还在大量换页就接着按住，最多 20 秒；
# 按住期间又冻结 / 解冻过（wd.tok 变了）时，前一次的定时不放
cd "$(dirname "$0")/.." || exit 1
fails=0; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for F in host/boot/lib/freeze.sh; do
    sed -n '/^wd_release_later() {/,/^}/p' $F > $T/fn.sh; grep -q wd.tok $T/fn.sh || { echo "FAIL $F: no token"; fails=1; continue; }
    one() { # 名字 换页计数序列 期望秒数（空 = 不放） [中途换 token]
        rm -rf $T/w; mkdir -p $T/w/fz/wd; echo "123 456" > $T/w/wd.cache; echo "$2" | tr ' ' '\n' > $T/w/seq; : > $T/w/n
        ( W=$T/w; FZ=$T/w/fz; LOG=$T/w/log
          sleep() { [ -n "$TOK" ] && echo other > $W/wd.tok; :; }
          ss_majflt() { echo x >> $W/n; sed -n "$(wc -l < $W/n | tr -d ' ')p" $W/seq; }
          wd_release() { echo released >> $W/rel; }; t() { echo "$*" >> $W/log; }
          TOK=$4; . $T/fn.sh; wd_release_later; wait )
        got=$(sed -n 's/.*released after \([0-9]*\)s.*/\1/p' $T/w/log 2>/dev/null)
        [ "$got" = "$3" ] || { echo "FAIL $F: $1: got '$got' want '$3'"; fails=1; }
    }
    one "页都在内存里" "1000 1010" 6
    one "换了两轮才安静" "1000 1900 2500 2520" 10
    one "一直在换" "0 500 1000 1500 2000 2500 3000 3500 4000 4500 5000" 20
    one "进程没了" "" 4
    one "又冻结过" "1000 1010" "" 1
done
[ $fails = 0 ] && echo "wd-hold-test: ok"; exit $fails
