#!/bin/sh
# 256 MB 机型（PW2 / KT2）：只编微信读书的热点方法，使用记录够了才编；别的应用、超时过的都不编
cd "$(dirname "$0")/.." || exit 1
C=host/boot/lib/compile.sh; fail=0; T=$(mktemp -d); SYS=$T
ok() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1 得到 $2 应为 $3"; fail=1; fi; }
eval "$(sed -n '/^compile_hot_ready()/,/^}/p' $C)"; eval "$(sed -n '/^compile_needed()/,/^}/p' $C)"
P=com.tencent.weread.eink; TO=1; CLOG=$T/clog; : > $CLOG
compile_timed_out() { return $TO; }; app_dir() { echo "$1-1"; }; compile_mode() { echo space; }; compile_pkg_mode() { echo speed-profile; }
odex_filter() { echo verify-at-runtime; }; compile_done_filter() { return 1; }; compile_aot_done() { return 1; }
n() { compile_needed "$@" && echo 1 || echo 0; }
COMPILE_HOT_ONLY=1
ok "没有使用记录：不编" "$(n $P)" 0
mkdir -p $T/data/misc/profiles/ref/$P $T/data/misc/profiles/cur/0/$P
dd if=/dev/zero of=$T/data/misc/profiles/ref/$P/primary.prof bs=2715 count=1 2>/dev/null
ok "只有自带的启动记录（2.7 KB）：不编" "$(n $P)" 0
dd if=/dev/zero of=$T/data/misc/profiles/cur/0/$P/primary.prof bs=9000 count=1 2>/dev/null
ok "用过一阵：编" "$(n $P)" 1
ok "旧代码失效、记录够：编" "$(n $P stale)" 1
ok "别的应用：不编" "$(n com.example.app)" 0
TO=0; ok "以前编超时过：不再试（不退到全量）" "$(n $P)" 0; ok "用户点名编：照编" "$(n $P force)" 1; TO=1
COMPILE_HOT_ONLY=0; ok "512 MB 机型不受影响" "$(n com.example.app)" 1
for m in pw2 kt2; do ok "$m 配置" "$(sed 's/ *#.*//' host/models/$m.conf | grep -cxE 'APP_COMPILE=auto|COMPILE_FILTER=space|COMPILE_HOT_ONLY=1|COMPILE_MIN_MB_LOW=80')" 4; done
ok "充电时的后台热点编译在这些机型上关掉" "$(sed -n '/^weread_profile_aot_tick()/,/^}/p' host/boot/lib/afterboot.sh | grep -c 'COMPILE_HOT_ONLY:-0}" = 1 \] && return 0')" 1
rm -rf "$T"; exit $fail
