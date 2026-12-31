#!/bin/sh
# #418（S8）：在线更新装好以后回 Kindle 不再完整停掉 Android（以前 stop.sh 再起 Kindle 界面，书库约 60 秒才能点）。
#  1 watchdog.sh do_exit：有 update.pending 时照常冻结回 Kindle，标记留着、不调 stop.sh
#  2 veradroid.sh 开头的快速恢复：有 update.pending 时不交给（加载着旧脚本的）命令监听解冻
#  3 vd_resume：冻着 + update.pending 时不解冻，往下冷启动（P=），放在“能不能用”检查和解冻之前
#  4 冷启动：stop.sh --stale 停掉旧 Android 之后才把标记删掉（断电 / 中途失败时标记还在或者本来就冷启动，更新不丢）
#  5 mini-update.sh 仍然先校验 sha256、原子替换，再写 build 和 update.pending
# 用法：sh tests/update_return_test.sh   全过返回 0
cd "$(dirname "$0")/.." || exit 2
V=host/boot/veradroid.sh
WD=host/boot/lib/watchdog.sh
MU=host/boot/lib/mini-update.sh
fail() { echo "FAIL: $*"; exit 1; }
for f in $V $WD $MU; do sh -n $f || fail "syntax $f"; done

# ---- 1 do_exit ----
de=$(awk '/^do_exit\(\) \{/ { p = 1 } p { print } p && /^}$/ { exit }' $WD)
[ -n "$de" ] || fail "do_exit not found"
echo "$de" | grep -q 'update.pending' || fail "do_exit no longer mentions update.pending"
# 只有空间不够的分支（update_space_ok 不过）才完整停止、删标记
ub=$(echo "$de" | awk '/if \[ -f "\$W\/update.pending" \]; then/ { p = 1 } p { print } p && /^    fi$/ { exit }')
[ -n "$ub" ] || fail "update.pending block not found in do_exit"
echo "$ub" | grep -q 'if update_space_ok; then' || fail "do_exit does not check free space before freezing with a pending update"
echo "$ub" | awk '/if update_space_ok; then/ { a = 1 } a && /else/ { e = 1 } e && /stop\.sh/ { ok = 1 } !e && /stop\.sh/ { bad = 1 } END { exit !(ok && !bad) }' \
    || fail "stop.sh must only be in the low-space branch"
us=$(awk '/^update_space_ok\(\) \{/ { p = 1 } p { print } p && /^}$/ { exit }' $WD)
[ -n "$us" ] || fail "update_space_ok not found"
echo "$us" | grep -q 'us_new \* 3 / 2 + \${UPDATE_FREEZE_RESERVE_KB:-102400}' || fail "space rule is not new x 1.5 + 100 MB"
pl=$(echo "$de" | grep -n 'update.pending' | head -1 | cut -d: -f1)
fl=$(echo "$de" | grep -n 'RETURN_MODE" = freeze' | head -1 | cut -d: -f1)
[ -n "$pl" ] && [ -n "$fl" ] && [ "$pl" -lt "$fl" ] || fail "update.pending note must come before the freeze branch"

# ---- 2 快速恢复 ----
grep -q 'if \[ -f \$_fw/frozen \] && \[ ! -f \$_fw/update.pending \] && ' $V || fail "fast thaw does not skip update.pending"

# ---- 3 vd_resume ----
rb=$(awk '/^vd_resume\(\) \{/ { p = 1 } p && /^vd_resume$/ { exit } p { print }' $V)
[ -n "$rb" ] || fail "vd_resume not found"
ul=$(echo "$rb" | grep -n '\[ -f \$W/frozen \] && \[ -f \$W/update.pending \]' | head -1 | cut -d: -f1)
al=$(echo "$rb" | grep -n 'au_why=\$(android_unusable' | head -1 | cut -d: -f1)
tl=$(echo "$rb" | grep -n 't "thaw requested"' | head -1 | cut -d: -f1)
[ -n "$ul" ] && [ -n "$al" ] && [ -n "$tl" ] && [ "$ul" -lt "$al" ] && [ "$al" -lt "$tl" ] || fail "pending check ($ul) must come before the usable check ($al) and the thaw ($tl)"
pb=$(echo "$rb" | awk '/\[ -f \$W\/frozen \] && \[ -f \$W\/update.pending \]/ { p = 1 } p { print } p && /^fi$/ { exit }')
echo "$pb" | grep -q '^    P=$' || fail "pending block does not clear P"

# ---- 4 冷启动消费标记 ----
sl=$(grep -n 'else sh \$VD/boot/stop.sh --stale' $V | head -1 | cut -d: -f1)
cl=$(grep -n '^\[ -f \$W/update.pending \] && { rm -f \$W/update.pending' $V | head -1 | cut -d: -f1)
[ -n "$sl" ] && [ -n "$cl" ] && [ "$sl" -lt "$cl" ] || fail "update.pending must be dropped only after stop.sh --stale ($sl / $cl)"
[ "$(grep -c 'rm -f \$W/update.pending' $V)" = 1 ] || fail "update.pending removed somewhere else in veradroid.sh"

# ---- 5 mini-update 校验 / 原子替换 / 标记顺序 ----
grep -q 'mini-update: boot sha256 mismatch' $MU || fail "boot bundle sha256 check gone"
grep -q 'mini-update: MiniStub sha256 mismatch' $MU || fail "MiniStub sha256 check gone"
grep -q 'mv "\$VD/boot" "\$VD/boot.old"' $MU || fail "atomic boot swap gone"
bl=$(grep -n 'mv -f "\$VD/build.tmp.\$\$" "\$VD/build"' $MU | head -1 | cut -d: -f1)
ml=$(grep -n 'touch "\$W/update.pending"' $MU | tail -1 | cut -d: -f1)
al2=$(grep -n 'mv -f "\$_mu_apk_tmp" "\$_mu_apk_dir/MiniStub.apk"' $MU | head -1 | cut -d: -f1)
[ -n "$bl" ] && [ -n "$ml" ] && [ -n "$al2" ] && [ "$al2" -lt "$bl" ] && [ "$bl" -lt "$ml" ] || fail "mini-update order: MiniStub ($al2) < build ($bl) < update.pending ($ml)"
echo "ok static"

# ---- 运行：do_exit 用桩跑一遍 ----
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p $T/w $T/x/ctl $T/fz $T/fwd $T/vd/boot
printf 'echo STOPPED >> %s/calls\n' "$T" > $T/vd/boot/stop.sh
cat > $T/run.sh <<EOF
W=$T/w; X=$T/x; FZ=$T/fz; FWD=$T/fwd; VD=$T/vd; RETURN_MODE=freeze
SYS=$T/sys
t() { echo "LOG \$*" >> $T/calls; }
df() { printf 'Filesystem 1K-blocks Used Available Use%% Mounted\nx 1 1 %s 1%% /\n' "\${FREE_KB:-999999999}"; }
du() { echo "\${NEW_KB:-1000} x"; }
$(echo "$us")
settings_load() { :; }; log_release() { :; }; alive() { return 1; }
android_freeze() { echo FROZE >> $T/calls; return 0; }
framework_start() { echo FW_START >> $T/calls; }
userstore_check() { :; }; input_release() { :; }
$(echo "$de")
do_exit
EOF
mkdir -p $T/sys/apks; : > $T/sys/system.sqsh.new; : > $T/sys/apks/MiniStub.apk
run_exit() { rm -rf $T/w/exiting $T/w/frozen $T/calls; ( sh $T/run.sh ) </dev/null >/dev/null 2>&1; }
touch $T/w/update.pending
run_exit
grep -q STOPPED $T/calls && fail "do_exit with update.pending called stop.sh"
grep -q FROZE $T/calls && grep -q FW_START $T/calls || fail "do_exit with update.pending did not freeze + start the Kindle UI"
[ -f $T/w/update.pending ] || fail "do_exit dropped update.pending"
[ -f $T/w/frozen ] || fail "do_exit did not mark frozen"
# 空间不够：新文件 3 x 40000 KB = 120000 KB，要 120000 x 1.5 + 102400 = 282400 KB；只剩 200000 KB → 退回完整停止并记日志
FREE_KB=200000 NEW_KB=40000; export FREE_KB NEW_KB
run_exit
grep -q STOPPED $T/calls || fail "low space: do_exit did not fall back to the full stop"
grep -q FROZE $T/calls && fail "low space: do_exit still froze"
grep -q 'LOG .*low space (free 200000 KB, need 282400 KB' $T/calls || fail "low space: no log line with the numbers"
[ -f $T/w/update.pending ] && fail "low space: update.pending kept after the full stop"
# 刚好够：282400 KB → 冻结
touch $T/w/update.pending; FREE_KB=282400; export FREE_KB
run_exit
grep -q STOPPED $T/calls && fail "enough space (exact): stopped"
grep -q 'LOG .*freezing as usual' $T/calls || fail "enough space: no freeze log"
unset FREE_KB NEW_KB
rm -f $T/w/update.pending
run_exit
grep -q STOPPED $T/calls && fail "do_exit without update stopped Android"
grep -q FROZE $T/calls || fail "do_exit without update did not freeze"
echo "ok do_exit"

# ---- 运行：vd_resume 的待装更新判断 ----
printf '%s\n' "$pb" > $T/pb.sh
sleep 30 & sp=$!
chk() { # frozen pending → 输出 P
    rm -f $T/w/frozen $T/w/update.pending; [ "$1" = 1 ] && touch $T/w/frozen; [ "$2" = 1 ] && touch $T/w/update.pending
    W=$T/w P=$sp sh -c 't() { :; }; vd_slog() { :; }; vd_lock_alive() { return 1; }; . '"$T"'/pb.sh; echo "$P"'
}
[ -z "$(chk 1 1)" ] || fail "frozen + pending: still thawing"
[ "$(chk 1 0)" = "$sp" ] || fail "frozen without pending: not thawing"
[ "$(chk 0 1)" = "$sp" ] || fail "running (not frozen) + pending: should keep the running Android"
kill $sp 2>/dev/null; wait $sp 2>/dev/null
echo "ok vd_resume"
echo "PASS update_return"
