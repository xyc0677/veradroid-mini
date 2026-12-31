#!/bin/sh
# 后台应用降优先级（bgnice.sh）少起进程：Mini 默认不开 vdmemd，bgnice_tick 每轮都整套跑，走查 12-25 按函数的表里占看门狗进程的 18%
# （四次 pidof、每个 zygote 一次 tr、每个应用进程一个 cat、每个线程一个 awk）。这里守住：取 nice / 开始时间不起 awk，读 adj 不起 cat，
# zygote 的 pid 记下来复用。真正的降 / 放回要在模拟器上看（走查）。
cd "$(dirname "$0")/.." || exit 1
F=host/boot/lib/bgnice.sh
fail=0
bad() { echo "FAIL $*"; fail=1; }
sh -n $F || bad "语法"
# 1 bgn_f：从 /proc/<pid>/stat 里 “) ” 后面取第 17（nice）和第 20（开始时间）个字段；命令名里带空格、括号也不受影响
out=$(sh -c "$(grep '^bgn_f() {' $F)"'
    ts="1234 (Binder:12 (3) x) S 77 77 0 0 -1 1077936448 9 0 0 0 5 3 0 0 30 10 14 0 98765 1000000 250 4294967295"
    bgn_f ${ts##*) }; echo "$BGN_NICE $BGN_ST"
    ts="55 (sh) R 1 2 3"; bgn_f ${ts##*) }; echo "[$BGN_NICE][$BGN_ST]"')
[ "$out" = '10 98765
[][]' ] || bad "bgn_f 取字段不对：$(echo "$out" | tr '\n' ' ')"
# 2 bgnice_run 里不再用 awk 取 nice、不再用 cat 读 oom_score_adj
B=$(awk '/^bgnice_run\(\)/,/^}/' $F)
echo "$B" | grep -q "awk '{print \$17}'" && bad "还在起 awk 取 nice"
echo "$B" | grep -q '\$(cat [^)]*oom_score_adj' && bad "还在起 cat 读 oom_score_adj"
echo "$B" | grep -q '\$(cat \$W/bgnice.val' && bad "还在起 cat 读 bgnice.val"
# 3 zygote 的 pid 有缓存，而且按开始时间核对（pid 被别的进程顶替时不能误用）
echo "$B" | grep -q 'rd _bz "\$W/bgnice.zy"' && echo "$B" | grep -q '"\$BGN_ST" = "\${_be#\*:}"' || bad "没有按“pid:开始时间”复用 zygote 的 pid"
echo "$B" | grep -q 'echo "\${_bz# }" > \$W/bgnice.zy' || bad "找到 zygote 以后没有记下来"
# 4 缓存有效时不走 pidof：用假的 /proc 跑不了（路径写死），这里只确认 pidof 那一段包在“缓存无效”的分支里
echo "$B" | awk '/\[ "\$_bz_ok" = 1 \] && \[ -n "\$zy" \] \|\| \{/ { blk = 1 } blk && /pidof zygote/ { ok = 1 } END { exit !ok }' || bad "pidof 不在“缓存无效才找”的分支里"
[ $fail = 0 ] && echo "bgnice_nofork_test: PASS" || exit 1
